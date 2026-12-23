import AudioToolbox
import CoreAudio
import CoreKit
import Foundation
import Synchronization

struct BiquadCoefficients {
    var b0: Float = 1
    var b1: Float = 0
    var b2: Float = 0
    var a1: Float = 0
    var a2: Float = 0
    var isBypass: Bool = true

    static let identity = BiquadCoefficients()

    static func lowShelf(sampleRate: Double, freq: Double, gainDB: Double, q: Double = 0.7071) -> BiquadCoefficients {
        guard abs(gainDB) >= 0.05, sampleRate > 1000 else { return .identity }
        let a = pow(10.0, gainDB / 40.0)
        let w0 = 2.0 * Double.pi * freq / sampleRate
        let cosW = cos(w0)
        let sinW = sin(w0)
        let alpha = sinW / (2.0 * q)
        let twoSqrtAAlpha = 2.0 * sqrt(a) * alpha

        let b0 = a * ((a + 1.0) - (a - 1.0) * cosW + twoSqrtAAlpha)
        let b1 = 2.0 * a * ((a - 1.0) - (a + 1.0) * cosW)
        let b2 = a * ((a + 1.0) - (a - 1.0) * cosW - twoSqrtAAlpha)
        let a0 = (a + 1.0) + (a - 1.0) * cosW + twoSqrtAAlpha
        let a1 = -2.0 * ((a - 1.0) + (a + 1.0) * cosW)
        let a2 = (a + 1.0) + (a - 1.0) * cosW - twoSqrtAAlpha

        return BiquadCoefficients(
            b0: Float(b0 / a0),
            b1: Float(b1 / a0),
            b2: Float(b2 / a0),
            a1: Float(a1 / a0),
            a2: Float(a2 / a0),
            isBypass: false
        )
    }

    static func peaking(sampleRate: Double, freq: Double, gainDB: Double, q: Double = 1.0) -> BiquadCoefficients {
        guard abs(gainDB) >= 0.05, sampleRate > 1000 else { return .identity }
        let a = pow(10.0, gainDB / 40.0)
        let w0 = 2.0 * Double.pi * freq / sampleRate
        let cosW = cos(w0)
        let sinW = sin(w0)
        let alpha = sinW / (2.0 * q)

        let b0 = 1.0 + alpha * a
        let b1 = -2.0 * cosW
        let b2 = 1.0 - alpha * a
        let a0 = 1.0 + alpha / a
        let a1 = -2.0 * cosW
        let a2 = 1.0 - alpha / a

        return BiquadCoefficients(
            b0: Float(b0 / a0),
            b1: Float(b1 / a0),
            b2: Float(b2 / a0),
            a1: Float(a1 / a0),
            a2: Float(a2 / a0),
            isBypass: false
        )
    }

    static func highShelf(sampleRate: Double, freq: Double, gainDB: Double, q: Double = 0.7071) -> BiquadCoefficients {
        guard abs(gainDB) >= 0.05, sampleRate > 1000 else { return .identity }
        let a = pow(10.0, gainDB / 40.0)
        let w0 = 2.0 * Double.pi * freq / sampleRate
        let cosW = cos(w0)
        let sinW = sin(w0)
        let alpha = sinW / (2.0 * q)
        let twoSqrtAAlpha = 2.0 * sqrt(a) * alpha

        let b0 = a * ((a + 1.0) + (a - 1.0) * cosW + twoSqrtAAlpha)
        let b1 = -2.0 * a * ((a - 1.0) + (a + 1.0) * cosW)
        let b2 = a * ((a + 1.0) + (a - 1.0) * cosW - twoSqrtAAlpha)
        let a0 = (a + 1.0) - (a - 1.0) * cosW + twoSqrtAAlpha
        let a1 = 2.0 * ((a - 1.0) - (a + 1.0) * cosW)
        let a2 = (a + 1.0) - (a - 1.0) * cosW - twoSqrtAAlpha

        return BiquadCoefficients(
            b0: Float(b0 / a0),
            b1: Float(b1 / a0),
            b2: Float(b2 / a0),
            a1: Float(a1 / a0),
            a2: Float(a2 / a0),
            isBypass: false
        )
    }
}

struct BiquadChannelState {
    var z1: Float = 0
    var z2: Float = 0

    @inline(__always)
    mutating func process(_ x: Float, coeff: BiquadCoefficients) -> Float {
        if coeff.isBypass { return x }
        let y = coeff.b0 * x + z1
        z1 = coeff.b1 * x - coeff.a1 * y + z2
        z2 = coeff.b2 * x - coeff.a2 * y
        return y
    }
}

/// The per-app gain and EQ. `render` runs on the realtime IO thread and only does atomic
/// loads and stores and arithmetic on preallocated state: no allocation, no locks. Profile
/// updates from the main actor are atomic stores, so they never wait for the IO thread.
final class LockFreeAppDSP: @unchecked Sendable {
    private static let maxChannels = 8

    private let gainBits = Atomic<UInt32>(Float(1.0).bitPattern)
    private let bassDBBits = Atomic<UInt32>(Float(0.0).bitPattern)
    private let midDBBits = Atomic<UInt32>(Float(0.0).bitPattern)
    private let trebleDBBits = Atomic<UInt32>(Float(0.0).bitPattern)
    private let eqEpoch = Atomic<UInt64>(1)

    private let renderCallbacks = Atomic<UInt64>(0)
    private let nonSilentCallbacks = Atomic<UInt64>(0)

    private let sampleRate: Double
    private var appliedEpoch: UInt64 = 0
    private var lowCoeff = BiquadCoefficients.identity
    private var midCoeff = BiquadCoefficients.identity
    private var highCoeff = BiquadCoefficients.identity
    private let lowStates: UnsafeMutablePointer<BiquadChannelState>
    private let midStates: UnsafeMutablePointer<BiquadChannelState>
    private let highStates: UnsafeMutablePointer<BiquadChannelState>

    init(sampleRate: Double, profile: AudioAppProfile) {
        self.sampleRate = sampleRate > 8_000 ? sampleRate : 48_000
        self.lowStates = .allocate(capacity: Self.maxChannels)
        self.midStates = .allocate(capacity: Self.maxChannels)
        self.highStates = .allocate(capacity: Self.maxChannels)
        self.lowStates.initialize(repeating: BiquadChannelState(), count: Self.maxChannels)
        self.midStates.initialize(repeating: BiquadChannelState(), count: Self.maxChannels)
        self.highStates.initialize(repeating: BiquadChannelState(), count: Self.maxChannels)
        update(profile: profile)
    }

    deinit {
        lowStates.deinitialize(count: Self.maxChannels)
        lowStates.deallocate()
        midStates.deinitialize(count: Self.maxChannels)
        midStates.deallocate()
        highStates.deinitialize(count: Self.maxChannels)
        highStates.deallocate()
    }

    func update(profile: AudioAppProfile) {
        let effectiveGain: Float = profile.isMuted ? 0.0 : Float(max(0.0, min(2.0, profile.volume)))
        gainBits.store(effectiveGain.bitPattern, ordering: .relaxed)
        bassDBBits.store(Float(max(-12.0, min(12.0, profile.bassDB))).bitPattern, ordering: .relaxed)
        midDBBits.store(Float(max(-12.0, min(12.0, profile.midDB))).bitPattern, ordering: .relaxed)
        trebleDBBits.store(Float(max(-12.0, min(12.0, profile.trebleDB))).bitPattern, ordering: .relaxed)
        eqEpoch.wrappingAdd(1, ordering: .releasing)
    }

    func telemetry() -> (callbacks: UInt64, nonSilent: UInt64) {
        (
            renderCallbacks.load(ordering: .relaxed),
            nonSilentCallbacks.load(ordering: .relaxed)
        )
    }

    @inline(__always)
    func render(
        inInputData: UnsafePointer<AudioBufferList>,
        outOutputData: UnsafeMutablePointer<AudioBufferList>
    ) {
        let epoch = eqEpoch.load(ordering: .acquiring)
        if epoch != appliedEpoch {
            appliedEpoch = epoch
            let bass = Double(Float(bitPattern: bassDBBits.load(ordering: .relaxed)))
            let mid = Double(Float(bitPattern: midDBBits.load(ordering: .relaxed)))
            let treble = Double(Float(bitPattern: trebleDBBits.load(ordering: .relaxed)))
            lowCoeff = BiquadCoefficients.lowShelf(sampleRate: sampleRate, freq: 120.0, gainDB: bass)
            midCoeff = BiquadCoefficients.peaking(sampleRate: sampleRate, freq: 1000.0, gainDB: mid)
            highCoeff = BiquadCoefficients.highShelf(sampleRate: sampleRate, freq: 8000.0, gainDB: treble)
        }

        let gain = Float(bitPattern: gainBits.load(ordering: .relaxed))
        let eqActive = !lowCoeff.isBypass || !midCoeff.isBypass || !highCoeff.isBypass
        let inputBuffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
        let outputBuffers = UnsafeMutableAudioBufferListPointer(outOutputData)

        let bufCount = min(inputBuffers.count, outputBuffers.count)
        var sawNonZeroInput = false

        for bIdx in 0..<bufCount {
            let inBuf = inputBuffers[bIdx]
            let outBuf = outputBuffers[bIdx]
            guard let inPtr = inBuf.mData?.assumingMemoryBound(to: Float.self),
                  let outPtr = outBuf.mData?.assumingMemoryBound(to: Float.self) else {
                continue
            }

            let inSamples = Int(inBuf.mDataByteSize) / MemoryLayout<Float>.size
            let outSamples = Int(outBuf.mDataByteSize) / MemoryLayout<Float>.size
            let sampleCount = min(inSamples, outSamples)
            let channels = max(1, Int(inBuf.mNumberChannels))

            if channels == 1 {
                let ch = min(bIdx, Self.maxChannels - 1)
                for i in 0..<sampleCount {
                    let raw = inPtr[i]
                    if abs(raw) > 1e-6 { sawNonZeroInput = true }
                    var s = raw
                    if eqActive {
                        s = lowStates[ch].process(s, coeff: lowCoeff)
                        s = midStates[ch].process(s, coeff: midCoeff)
                        s = highStates[ch].process(s, coeff: highCoeff)
                    }
                    s *= gain
                    if s > 0.98 || s < -0.98 {
                        s = tanhf(s)
                    }
                    outPtr[i] = s
                }
            } else {
                let frames = sampleCount / channels
                for f in 0..<frames {
                    let base = f * channels
                    for c in 0..<channels {
                        let idx = base + c
                        let raw = inPtr[idx]
                        if abs(raw) > 1e-6 { sawNonZeroInput = true }
                        var s = raw
                        if eqActive {
                            let ch = min(c, Self.maxChannels - 1)
                            s = lowStates[ch].process(s, coeff: lowCoeff)
                            s = midStates[ch].process(s, coeff: midCoeff)
                            s = highStates[ch].process(s, coeff: highCoeff)
                        }
                        s *= gain
                        if s > 0.98 || s < -0.98 {
                            s = tanhf(s)
                        }
                        outPtr[idx] = s
                    }
                }
            }
        }

        renderCallbacks.wrappingAdd(1, ordering: .relaxed)
        if sawNonZeroInput {
            nonSilentCallbacks.wrappingAdd(1, ordering: .relaxed)
        }
    }
}

enum ProcessTapError: LocalizedError, Equatable {
    case tapCreationFailed(OSStatus)
    case tapUIDUnavailable
    case aggregateCreationFailed(OSStatus)
    case ioProcCreationFailed(OSStatus)
    case deviceStartFailed(OSStatus)

    var errorDescription: String? {
        switch self {
        case .tapCreationFailed(let s):
            return String(localized: "Could not create process audio tap (OSStatus \(s)).")
        case .tapUIDUnavailable:
            return String(localized: "Audio tap UID could not be queried.")
        case .aggregateCreationFailed(let s):
            return String(localized: "Could not create private aggregate device (OSStatus \(s)).")
        case .ioProcCreationFailed(let s):
            return String(localized: "Could not attach CoreAudio IOProc (OSStatus \(s)).")
        case .deviceStartFailed(let s):
            return String(localized: "Could not start aggregate audio device (OSStatus \(s)).")
        }
    }

    var status: OSStatus? {
        switch self {
        case .tapCreationFailed(let s), .aggregateCreationFailed(let s), .ioProcCreationFailed(let s), .deviceStartFailed(let s):
            return s
        case .tapUIDUnavailable:
            return nil
        }
    }
}

/// One process tap, its private aggregate device and IO proc. Every method, `init` and
/// `deinit` included, makes synchronous HAL calls (`AudioDeviceStop` waits for the IO proc),
/// so sessions live only inside `AudioTapEngine` on the work queue.
final class ProcessAudioTapSession {
    let appKey: String
    let pid: pid_t
    let processObjectID: AudioObjectID
    let targetOutputUID: String
    let dsp: LockFreeAppDSP

    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateDeviceID: AudioDeviceID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?
    private var isStarted = false

    init(
        appKey: String,
        pid: pid_t,
        processObjectID: AudioObjectID,
        targetOutputUID: String,
        profile: AudioAppProfile
    ) throws {
        self.appKey = appKey
        self.pid = pid
        self.processObjectID = processObjectID
        self.targetOutputUID = targetOutputUID

        let tapDescription = CATapDescription(stereoMixdownOfProcesses: [processObjectID])
        tapDescription.name = "Rig Tap (\(pid))"
        tapDescription.isPrivate = true
        tapDescription.muteBehavior = .mutedWhenTapped

        var createdTapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(tapDescription, &createdTapID)
        guard tapStatus == noErr, createdTapID != kAudioObjectUnknown else {
            throw ProcessTapError.tapCreationFailed(tapStatus)
        }
        self.tapID = createdTapID

        guard let tapUID = CoreAudioHAL.tapUID(createdTapID) else {
            AudioHardwareDestroyProcessTap(createdTapID)
            self.tapID = kAudioObjectUnknown
            throw ProcessTapError.tapUIDUnavailable
        }

        let aggregateUID = "\(CoreAudioHAL.rigAggregatePrefix)\(UUID().uuidString)"
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Rig Per-App Audio (\(pid))",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceMainSubDeviceKey: targetOutputUID,
            kAudioAggregateDeviceClockDeviceKey: targetOutputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: targetOutputUID]
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUID,
                    kAudioSubTapDriftCompensationKey: true
                ]
            ]
        ]

        var createdAggID = AudioDeviceID(kAudioObjectUnknown)
        let aggStatus = AudioHardwareCreateAggregateDevice(description as CFDictionary, &createdAggID)
        guard aggStatus == noErr, createdAggID != kAudioObjectUnknown else {
            AudioHardwareDestroyProcessTap(createdTapID)
            self.tapID = kAudioObjectUnknown
            throw ProcessTapError.aggregateCreationFailed(aggStatus)
        }
        self.aggregateDeviceID = createdAggID

        let rate = CoreAudioHAL.tapFormat(createdTapID)?.mSampleRate ?? CoreAudioHAL.nominalSampleRate(createdAggID)
        let dspEngine = LockFreeAppDSP(sampleRate: rate, profile: profile)
        self.dsp = dspEngine

        var createdIOProc: AudioDeviceIOProcID?
        let ioStatus = AudioDeviceCreateIOProcIDWithBlock(&createdIOProc, createdAggID, nil) { _, inInputData, _, outOutputData, _ in
            dspEngine.render(inInputData: inInputData, outOutputData: outOutputData)
        }
        guard ioStatus == noErr, let createdIOProc else {
            AudioHardwareDestroyAggregateDevice(createdAggID)
            AudioHardwareDestroyProcessTap(createdTapID)
            self.aggregateDeviceID = kAudioObjectUnknown
            self.tapID = kAudioObjectUnknown
            throw ProcessTapError.ioProcCreationFailed(ioStatus)
        }
        self.ioProcID = createdIOProc

        let startStatus = AudioDeviceStart(createdAggID, createdIOProc)
        guard startStatus == noErr else {
            AudioDeviceDestroyIOProcID(createdAggID, createdIOProc)
            AudioHardwareDestroyAggregateDevice(createdAggID)
            AudioHardwareDestroyProcessTap(createdTapID)
            self.ioProcID = nil
            self.aggregateDeviceID = kAudioObjectUnknown
            self.tapID = kAudioObjectUnknown
            throw ProcessTapError.deviceStartFailed(startStatus)
        }
        self.isStarted = true
    }

    func update(profile: AudioAppProfile) {
        dsp.update(profile: profile)
    }

    func stop() {
        if isStarted, aggregateDeviceID != kAudioObjectUnknown, let ioProcID {
            _ = AudioDeviceStop(aggregateDeviceID, ioProcID)
            isStarted = false
        }
        if aggregateDeviceID != kAudioObjectUnknown, let ioProcID {
            _ = AudioDeviceDestroyIOProcID(aggregateDeviceID, ioProcID)
            self.ioProcID = nil
        }
        if aggregateDeviceID != kAudioObjectUnknown {
            _ = AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = kAudioObjectUnknown
        }
        if tapID != kAudioObjectUnknown {
            _ = AudioHardwareDestroyProcessTap(tapID)
            tapID = kAudioObjectUnknown
        }
    }

    deinit {
        stop()
    }
}

extension ProcessAudioTapSession {
    var identity: TapIdentity {
        TapIdentity(processObjectID: processObjectID, outputUID: targetOutputUID)
    }
}

/// What the main actor keeps of a running tap: enough to update its gain and EQ and read
/// its telemetry, both lock-free. The session itself stays on the work queue.
struct TapHandle: Sendable {
    let sessionID: UInt64
    let identity: TapIdentity
    let dsp: LockFreeAppDSP
}

struct TapReconcileResult: Sendable {
    /// Every tap running after the pass, by app key.
    var active: [String: TapHandle]
    /// Keys whose tap was created in this pass.
    var started: [String]
    var failures: [String: TapFailureKind]
}

/// Owns one runtime generation's process taps (§3.2, §9). It is confined to the module's
/// serial work queue: every call comes through `rt.blocking` or `rt.workQueue`, because
/// tap and aggregate device create and teardown are synchronous round trips to coreaudiod
/// that can block for seconds (A1). The engine is the source of truth: each pass diffs
/// the wanted taps against the sessions it really has, so a pass the main actor gave up on
/// (timed out) cannot leave the two views apart for longer than the next pass.
final class AudioTapEngine: @unchecked Sendable {
    // Touched only on the module's serial work queue.
    private var sessions: [String: ProcessAudioTapSession] = [:]
    private var sessionIDs: [String: UInt64] = [:]
    private var nextSessionID: UInt64 = 0

    func reconcile(_ desired: [String: TapRequest]) -> TapReconcileResult {
        #if DEBUG
        dispatchPrecondition(condition: .notOnQueue(.main))
        #endif
        let diff = TapDiff.compute(
            current: sessions.mapValues(\.identity),
            desired: desired.mapValues(\.identity)
        )
        for key in diff.stop {
            sessions.removeValue(forKey: key)?.stop()
            sessionIDs.removeValue(forKey: key)
        }

        var started: [String] = []
        var failures: [String: TapFailureKind] = [:]
        for key in diff.start {
            guard let request = desired[key] else { continue }
            do {
                let session = try ProcessAudioTapSession(
                    appKey: key,
                    pid: request.pid,
                    processObjectID: request.identity.processObjectID,
                    targetOutputUID: request.identity.outputUID,
                    profile: request.profile
                )
                nextSessionID &+= 1
                sessions[key] = session
                sessionIDs[key] = nextSessionID
                started.append(key)
            } catch let error as ProcessTapError {
                failures[key] = TapFailureKind.classify(error)
            } catch {
                failures[key] = .other(nil)
            }
        }

        // Profiles of running taps are pushed by the main actor, which always has the
        // newest one; a plan made before a slider moved must not overwrite it.
        return TapReconcileResult(active: handles(), started: started, failures: failures)
    }

    func stopAll() {
        #if DEBUG
        dispatchPrecondition(condition: .notOnQueue(.main))
        #endif
        let all = sessions
        sessions.removeAll()
        sessionIDs.removeAll()
        for session in all.values {
            session.stop()
        }
    }

    private func handles() -> [String: TapHandle] {
        var result: [String: TapHandle] = [:]
        for (key, session) in sessions {
            result[key] = TapHandle(sessionID: sessionIDs[key] ?? 0, identity: session.identity, dsp: session.dsp)
        }
        return result
    }
}
