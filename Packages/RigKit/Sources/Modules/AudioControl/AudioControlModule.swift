import AppKit
import AudioToolbox
import Carbon
import CoreAudio
import CoreKit
import CoreUI
import Foundation
import Observation
import SwiftUI
import Synchronization

// MARK: - Data Models

public struct AudioDeviceInfo: Identifiable, Hashable, Sendable {
    public let id: AudioDeviceID
    public let uid: String
    public let name: String
    public let hasInput: Bool
    public let hasOutput: Bool
    public let transportType: UInt32

    public var isBluetooth: Bool {
        transportType == kAudioDeviceTransportTypeBluetooth
            || transportType == kAudioDeviceTransportTypeBluetoothLE
    }
}

public struct AudioAppProfile: Codable, Equatable, Sendable {
    public var volume: Double
    public var isMuted: Bool
    public var bassDB: Double
    public var midDB: Double
    public var trebleDB: Double
    public var outputDeviceUID: String?

    public init(
        volume: Double = 1.0,
        isMuted: Bool = false,
        bassDB: Double = 0.0,
        midDB: Double = 0.0,
        trebleDB: Double = 0.0,
        outputDeviceUID: String? = nil
    ) {
        self.volume = volume
        self.isMuted = isMuted
        self.bassDB = bassDB
        self.midDB = midDB
        self.trebleDB = trebleDB
        self.outputDeviceUID = outputDeviceUID
    }

    public var isDefault: Bool {
        abs(volume - 1.0) < 0.005
            && !isMuted
            && abs(bassDB) < 0.05
            && abs(midDB) < 0.05
            && abs(trebleDB) < 0.05
            && (outputDeviceUID == nil || outputDeviceUID?.isEmpty == true)
    }
}

public struct ActiveAudioApp: Identifiable, Equatable, Sendable {
    public let id: String // bundleID or "pid:<pid>"
    public let pid: pid_t
    public let processObjectID: AudioObjectID
    public let name: String
    public let bundleID: String?
    public let isRunningOutput: Bool
    public var profile: AudioAppProfile
    public var isTapped: Bool

    public static func == (lhs: ActiveAudioApp, rhs: ActiveAudioApp) -> Bool {
        lhs.id == rhs.id
            && lhs.pid == rhs.pid
            && lhs.processObjectID == rhs.processObjectID
            && lhs.name == rhs.name
            && lhs.bundleID == rhs.bundleID
            && lhs.isRunningOutput == rhs.isRunningOutput
            && lhs.profile == rhs.profile
            && lhs.isTapped == rhs.isTapped
    }
}

private struct AudioControlConfig: Codable, Equatable, Sendable {
    var bluetoothMicLockEnabled: Bool = false
    var preferredInputDeviceUID: String = ""
    var showMicMenuBarIcon: Bool = false
    var perAppMixerEnabled: Bool = false
    var appProfiles: [String: AudioAppProfile] = [:]
}

// MARK: - Observable State

@MainActor
@Observable
public final class AudioControlState {
    public var outputDevices: [AudioDeviceInfo] = []
    public var inputDevices: [AudioDeviceInfo] = []
    public var defaultOutputDeviceID: AudioDeviceID = 0
    public var defaultInputDeviceID: AudioDeviceID = 0
    public var masterVolume: Double = 0.75
    public var masterMuted: Bool = false
    public var isMicMuted: Bool = false
    public var activeApps: [ActiveAudioApp] = []
    public var audioCapturePermissionWarning: String?
    public var bluetoothMicLockEnabled: Bool = false
    public var preferredInputDeviceUID: String = ""
    public var showMicMenuBarIcon: Bool = false
    public var perAppMixerEnabled: Bool = false
    public var lastBluetoothLockEvent: String?

    public var defaultOutputDevice: AudioDeviceInfo? {
        outputDevices.first { $0.id == defaultOutputDeviceID }
    }

    public var defaultInputDevice: AudioDeviceInfo? {
        inputDevices.first { $0.id == defaultInputDeviceID }
    }

    public var nonBluetoothInputDevices: [AudioDeviceInfo] {
        inputDevices.filter { !$0.isBluetooth }
    }

    public var preferredInputDeviceName: String? {
        inputDevices.first { $0.uid == preferredInputDeviceUID }?.name
    }
}

// MARK: - CoreAudio Hardware Utilities

private enum CoreAudioHAL {
    static let rigAggregatePrefix = "ai.minocorp.rig.tap."

    static func listDevices() -> [AudioDeviceInfo] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size
        ) == noErr, size > 0 else {
            return []
        }

        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = Array(repeating: AudioDeviceID(0), count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &ids
        ) == noErr else {
            return []
        }

        var devices: [AudioDeviceInfo] = []
        devices.reserveCapacity(ids.count)
        for deviceID in ids {
            guard let uid = deviceUID(deviceID), !uid.hasPrefix(rigAggregatePrefix) else { continue }
            let name = deviceName(deviceID) ?? "Audio Device"
            let hasInput = channelCount(deviceID: deviceID, scope: kAudioDevicePropertyScopeInput) > 0
            let hasOutput = channelCount(deviceID: deviceID, scope: kAudioDevicePropertyScopeOutput) > 0
            guard hasInput || hasOutput else { continue }
            let transport = transportType(deviceID)
            devices.append(AudioDeviceInfo(
                id: deviceID,
                uid: uid,
                name: name,
                hasInput: hasInput,
                hasOutput: hasOutput,
                transportType: transport
            ))
        }
        return devices.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func defaultDevice(isInput: Bool) -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: isInput ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        ) == noErr else {
            return 0
        }
        return deviceID
    }

    @discardableResult
    static func setDefaultDevice(_ deviceID: AudioDeviceID, isInput: Bool) -> Bool {
        var mutableID = deviceID
        var address = AudioObjectPropertyAddress(
            mSelector: isInput ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            UInt32(MemoryLayout<AudioDeviceID>.size),
            &mutableID
        )
        return status == noErr
    }

    static func deviceUID(_ deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        return copyCFStringProperty(objectID: deviceID, address: &address)
    }

    static func deviceName(_ deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        return copyCFStringProperty(objectID: deviceID, address: &address)
    }

    static func transportType(_ deviceID: AudioDeviceID) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr else {
            return 0
        }
        return value
    }

    static func nominalSampleRate(_ deviceID: AudioDeviceID) -> Double {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate: Float64 = 48_000
        var size = UInt32(MemoryLayout<Float64>.size)
        if AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rate) == noErr, rate > 8_000 {
            return rate
        }
        return 48_000
    }

    static func channelCount(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return 0
        }
        let rawBuffer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawBuffer.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, rawBuffer) == noErr else {
            return 0
        }
        let listPtr = rawBuffer.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(listPtr)
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func getVolume(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Float? {
        var virtualAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &virtualAddr) {
            var vol: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(deviceID, &virtualAddr, 0, nil, &size, &vol) == noErr {
                return vol
            }
        }
        for element: UInt32 in [kAudioObjectPropertyElementMain, 1, 2] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: scope,
                mElement: element
            )
            guard AudioObjectHasProperty(deviceID, &addr) else { continue }
            var vol: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &vol) == noErr {
                return vol
            }
        }
        return nil
    }

    @discardableResult
    static func setVolume(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope, value: Float) -> Bool {
        let clamped = max(0.0, min(1.0, value))
        var virtualAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var settable: DarwinBoolean = false
        if AudioObjectHasProperty(deviceID, &virtualAddr),
           AudioObjectIsPropertySettable(deviceID, &virtualAddr, &settable) == noErr,
           settable.boolValue {
            var vol = Float32(clamped)
            if AudioObjectSetPropertyData(deviceID, &virtualAddr, 0, nil, UInt32(MemoryLayout<Float32>.size), &vol) == noErr {
                return true
            }
        }

        var wroteAny = false
        for element: UInt32 in [kAudioObjectPropertyElementMain, 1, 2] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: scope,
                mElement: element
            )
            var elemSettable: DarwinBoolean = false
            guard AudioObjectHasProperty(deviceID, &addr),
                  AudioObjectIsPropertySettable(deviceID, &addr, &elemSettable) == noErr,
                  elemSettable.boolValue else { continue }
            var vol = Float32(clamped)
            if AudioObjectSetPropertyData(deviceID, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &vol) == noErr {
                wroteAny = true
            }
        }
        return wroteAny
    }

    static func getMute(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool? {
        for element: UInt32 in [kAudioObjectPropertyElementMain, 1, 2] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: scope,
                mElement: element
            )
            guard AudioObjectHasProperty(deviceID, &addr) else { continue }
            var muted: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &muted) == noErr {
                return muted != 0
            }
        }
        return nil
    }

    @discardableResult
    static func setMute(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope, muted: Bool) -> Bool {
        var wroteAny = false
        for element: UInt32 in [kAudioObjectPropertyElementMain, 1, 2] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: scope,
                mElement: element
            )
            var settable: DarwinBoolean = false
            guard AudioObjectHasProperty(deviceID, &addr),
                  AudioObjectIsPropertySettable(deviceID, &addr, &settable) == noErr,
                  settable.boolValue else { continue }
            var value: UInt32 = muted ? 1 : 0
            if AudioObjectSetPropertyData(deviceID, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr {
                wroteAny = true
            }
        }
        return wroteAny
    }

    struct RawAudioProcess: Sendable {
        let objectID: AudioObjectID
        let pid: pid_t
        let bundleID: String?
        let isRunningOutput: Bool
    }

    static func listAudioProcesses() -> [RawAudioProcess] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size
        ) == noErr, size > 0 else {
            return []
        }

        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var objectIDs = Array(repeating: AudioObjectID(0), count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &objectIDs
        ) == noErr else {
            return []
        }

        let selfPID = ProcessInfo.processInfo.processIdentifier
        var result: [RawAudioProcess] = []
        result.reserveCapacity(objectIDs.count)

        for objID in objectIDs {
            var pidAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyPID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            guard AudioObjectGetPropertyData(objID, &pidAddr, 0, nil, &pidSize, &pid) == noErr,
                  pid > 0, pid != selfPID else {
                continue
            }

            var outAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningOutput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var runningOut: UInt32 = 0
            var outSize = UInt32(MemoryLayout<UInt32>.size)
            _ = AudioObjectGetPropertyData(objID, &outAddr, 0, nil, &outSize, &runningOut)

            var bidAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyBundleID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let bundleID = copyCFStringProperty(objectID: objID, address: &bidAddr)

            result.append(RawAudioProcess(
                objectID: objID,
                pid: pid,
                bundleID: bundleID,
                isRunningOutput: runningOut != 0
            ))
        }
        return result
    }

    static func tapUID(_ tapID: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        return copyCFStringProperty(objectID: tapID, address: &address)
    }

    static func tapFormat(_ tapID: AudioObjectID) -> AudioStreamBasicDescription? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &asbd) == noErr else {
            return nil
        }
        return asbd
    }

    private static func copyCFStringProperty(objectID: AudioObjectID, address: inout AudioObjectPropertyAddress) -> String? {
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &cfStr) { ptr in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, ptr)
        }
        guard status == noErr, let unwrapped = cfStr?.takeRetainedValue() else {
            return nil
        }
        let s = unwrapped as String
        return s.isEmpty ? nil : s
    }
}

// MARK: - Lock-Free Real-Time DSP Processor (Zero Allocations / Zero Locks on Audio Thread)

private struct BiquadCoefficients {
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

private struct BiquadChannelState {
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

/// Real-time safe DSP engine shared between MainActor writers and the CoreAudio IOProc callback.
/// All cross-thread parameters use `Synchronization.Atomic` with relaxed ordering; filter state
/// lives in preallocated inline buffers touched exclusively on the CoreAudio render thread.
private final class LockFreeAppDSP: @unchecked Sendable {
    private static let maxChannels = 8

    // Atomic parameters written on MainActor, read lock-free on CoreAudio IOProc thread.
    private let gainBits = Atomic<UInt32>(Float(1.0).bitPattern)
    private let bassDBBits = Atomic<UInt32>(Float(0.0).bitPattern)
    private let midDBBits = Atomic<UInt32>(Float(0.0).bitPattern)
    private let trebleDBBits = Atomic<UInt32>(Float(0.0).bitPattern)
    private let eqEpoch = Atomic<UInt64>(1)

    // Telemetry written on CoreAudio IOProc thread, read on MainActor for silence/permission detection.
    private let renderCallbacks = Atomic<UInt64>(0)
    private let nonSilentCallbacks = Atomic<UInt64>(0)

    // Audio-thread-only state (preallocated before AudioDeviceStart; never mutated off-thread).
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
                // Non-interleaved buffer: channel index matches buffer index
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
                // Interleaved buffer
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

// MARK: - CoreAudio Process Tap Session

private enum ProcessTapError: LocalizedError {
    case tapCreationFailed(OSStatus)
    case tapUIDUnavailable
    case aggregateCreationFailed(OSStatus)
    case ioProcCreationFailed(OSStatus)
    case deviceStartFailed(OSStatus)

    var errorDescription: String? {
        switch self {
        case .tapCreationFailed(let s):
            return "Could not create process audio tap (OSStatus \(s)). Grant System Audio Recording permission."
        case .tapUIDUnavailable:
            return "Audio tap UID could not be queried."
        case .aggregateCreationFailed(let s):
            return "Could not create private aggregate device (OSStatus \(s))."
        case .ioProcCreationFailed(let s):
            return "Could not attach CoreAudio IOProc (OSStatus \(s))."
        case .deviceStartFailed(let s):
            return "Could not start aggregate audio device (OSStatus \(s))."
        }
    }
}

private final class ProcessAudioTapSession {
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

// MARK: - Menu Bar Target Helper

@MainActor
private final class AudioStatusBarTarget: NSObject {
    let onClick: @MainActor () -> Void
    init(onClick: @escaping @MainActor () -> Void) {
        self.onClick = onClick
    }
    @objc func handleClick(_ sender: Any?) {
        onClick()
    }
}

// MARK: - AudioControlModule

@MainActor
public final class AudioControlModule: UtilityModule {
    public let id = RigModuleID.audioControl
    public let name = "Audio Control"
    public let summary = "Per-app volume & EQ mixer, global mic mute, and Bluetooth mic lock"
    public let category: ModuleCategory = .hardwareAndAudio
    public let symbolName = "speaker.wave.2"
    public let keywords: [String] = [
        "audio", "volume", "mixer", "eq", "equalizer", "mic", "microphone",
        "mute", "airpods", "bluetooth", "hfp", "sco", "output", "input", "sound"
    ]
    public let requiredPermissions: Set<SystemPermission> = []
    public let optionalPermissions: Set<SystemPermission> = [.audioCapture]
    public let supportsControlCenter = true
    public let defaultControlCenterPinned = true

    public let defaultHotkeys: [String: HotkeySpec] = [
        "audioControl.toggleMicMute": HotkeySpec(
            keyCode: UInt32(kVK_ANSI_M),
            modifiers: ["control", "option", "shift"]
        )
    ]

    public let hotkeyDescriptors: [HotkeyDescriptor] = [
        HotkeyDescriptor(
            id: "audioControl.toggleMicMute",
            moduleID: RigModuleID.audioControl,
            moduleName: "Audio Control",
            actionTitle: "Toggle Global Mic Mute",
            usesCarbonEngine: true
        )
    ]

    public let state = AudioControlState()

    private weak var moduleContext: ModuleContext?
    private var config = AudioControlConfig()

    // CoreAudio property listeners
    private var listeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    // Global mic mute scalar fallback tracking
    private var savedInputVolumeByDevice: [AudioDeviceID: Float] = [:]

    // Bluetooth Mic Lock toast debounce
    private var lastBluetoothToastDate: Date = .distantPast

    // Optional dedicated mic status bar item
    private var micStatusItem: NSStatusItem?
    private var micStatusTarget: AudioStatusBarTarget?

    // Active per-app CoreAudio process taps
    private var tapSessions: [String: ProcessAudioTapSession] = [:]
    private var silenceCheckTasks: [String: Task<Void, Never>] = [:]
    private var processRefreshTimer: Timer?
    private var appIconCache: [String: NSImage] = [:]

    public init() {}

    public func start(context: ModuleContext) async throws {
        moduleContext = context
        loadConfig(from: context.configStore)

        context.hotkeyRegistry.bindCarbonAction(id: "audioControl.toggleMicMute") { [weak self] in
            self?.toggleGlobalMicMute()
        }

        installHardwareListeners()
        refreshDevicesAndLevels()
        enforceBluetoothMicLockIfNeeded(showHUD: false)
        syncMicMenuBarItem()
        refreshActiveAudioApps()

        processRefreshTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshActiveAudioApps()
            }
        }
    }

    public func stop() async {
        processRefreshTimer?.invalidate()
        processRefreshTimer = nil

        for task in silenceCheckTasks.values {
            task.cancel()
        }
        silenceCheckTasks.removeAll()

        for session in tapSessions.values {
            session.stop()
        }
        tapSessions.removeAll()

        removeHardwareListeners()
        removeMicMenuBarItem()
        moduleContext?.hotkeyRegistry.unbindCarbonAction(id: "audioControl.toggleMicMute")
    }

    public func reloadConfig(context: ModuleContext) async {
        loadConfig(from: context.configStore)
        syncMicMenuBarItem()
        enforceBluetoothMicLockIfNeeded(showHUD: false)
        reconcilePerAppTaps()
    }

    // MARK: - Config Persistence

    private func loadConfig(from store: ConfigStore) {
        config = store.decodeModuleConfig(AudioControlConfig.self, moduleID: id, default: AudioControlConfig())
        state.bluetoothMicLockEnabled = config.bluetoothMicLockEnabled
        state.preferredInputDeviceUID = config.preferredInputDeviceUID
        state.showMicMenuBarIcon = config.showMicMenuBarIcon
        state.perAppMixerEnabled = config.perAppMixerEnabled
    }

    private func persistConfig() {
        config.bluetoothMicLockEnabled = state.bluetoothMicLockEnabled
        config.preferredInputDeviceUID = state.preferredInputDeviceUID
        config.showMicMenuBarIcon = state.showMicMenuBarIcon
        config.perAppMixerEnabled = state.perAppMixerEnabled
        moduleContext?.configStore.encodeModuleConfig(config, moduleID: id)
    }

    // MARK: - CoreAudio Listeners

    private func installHardwareListeners() {
        removeHardwareListeners()
        let systemObj = AudioObjectID(kAudioObjectSystemObject)
        let selectors: [AudioObjectPropertySelector] = [
            kAudioHardwarePropertyDevices,
            kAudioHardwarePropertyDefaultOutputDevice,
            kAudioHardwarePropertyDefaultInputDevice,
            kAudioHardwarePropertyProcessObjectList
        ]

        for selector in selectors {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.handleHardwarePropertyChanged(selector: selector)
                }
            }
            if AudioObjectAddPropertyListenerBlock(systemObj, &address, DispatchQueue.main, block) == noErr {
                listeners.append((systemObj, address, block))
            }
        }
    }

    private func removeHardwareListeners() {
        for (objID, addr, block) in listeners {
            var mutableAddr = addr
            _ = AudioObjectRemovePropertyListenerBlock(objID, &mutableAddr, DispatchQueue.main, block)
        }
        listeners.removeAll()
    }

    private func handleHardwarePropertyChanged(selector: AudioObjectPropertySelector) {
        switch selector {
        case kAudioHardwarePropertyDefaultInputDevice:
            refreshDevicesAndLevels()
            enforceBluetoothMicLockIfNeeded(showHUD: true)
            updateMicMenuBarIcon()
        case kAudioHardwarePropertyDefaultOutputDevice:
            refreshDevicesAndLevels()
            reconcilePerAppTaps()
        case kAudioHardwarePropertyDevices:
            refreshDevicesAndLevels()
            enforceBluetoothMicLockIfNeeded(showHUD: false)
            reconcilePerAppTaps()
        case kAudioHardwarePropertyProcessObjectList:
            refreshActiveAudioApps()
        default:
            break
        }
    }

    // MARK: - Device & Master Volume Control

    public func refreshDevicesAndLevels() {
        let all = CoreAudioHAL.listDevices()
        state.outputDevices = all.filter(\.hasOutput)
        state.inputDevices = all.filter(\.hasInput)
        state.defaultOutputDeviceID = CoreAudioHAL.defaultDevice(isInput: false)
        state.defaultInputDeviceID = CoreAudioHAL.defaultDevice(isInput: true)

        if state.defaultOutputDeviceID != 0 {
            if let vol = CoreAudioHAL.getVolume(deviceID: state.defaultOutputDeviceID, scope: kAudioDevicePropertyScopeOutput) {
                state.masterVolume = Double(vol)
            }
            if let muted = CoreAudioHAL.getMute(deviceID: state.defaultOutputDeviceID, scope: kAudioDevicePropertyScopeOutput) {
                state.masterMuted = muted
            }
        }

        if state.defaultInputDeviceID != 0 {
            if let muted = CoreAudioHAL.getMute(deviceID: state.defaultInputDeviceID, scope: kAudioDevicePropertyScopeInput) {
                state.isMicMuted = muted
            } else if let vol = CoreAudioHAL.getVolume(deviceID: state.defaultInputDeviceID, scope: kAudioDevicePropertyScopeInput) {
                state.isMicMuted = vol <= 0.001
            }
        }
        updateMicMenuBarIcon()
    }

    public func selectOutputDevice(_ deviceID: AudioDeviceID) {
        guard CoreAudioHAL.setDefaultDevice(deviceID, isInput: false) else { return }
        refreshDevicesAndLevels()
        reconcilePerAppTaps()
        if let name = state.defaultOutputDevice?.name {
            HUDController.shared.show(symbol: "speaker.wave.2.fill", title: "Audio Output", subtitle: name)
        }
    }

    public func selectInputDevice(_ deviceID: AudioDeviceID) {
        guard CoreAudioHAL.setDefaultDevice(deviceID, isInput: true) else { return }
        refreshDevicesAndLevels()
        if let name = state.defaultInputDevice?.name {
            HUDController.shared.show(symbol: "mic.fill", title: "Audio Input", subtitle: name)
        }
    }

    public func setMasterVolume(_ value: Double) {
        let clamped = max(0.0, min(1.0, value))
        state.masterVolume = clamped
        guard state.defaultOutputDeviceID != 0 else { return }
        _ = CoreAudioHAL.setVolume(
            deviceID: state.defaultOutputDeviceID,
            scope: kAudioDevicePropertyScopeOutput,
            value: Float(clamped)
        )
        if clamped > 0.01 && state.masterMuted {
            setMasterMuted(false)
        }
    }

    public func setMasterMuted(_ muted: Bool) {
        state.masterMuted = muted
        guard state.defaultOutputDeviceID != 0 else { return }
        _ = CoreAudioHAL.setMute(
            deviceID: state.defaultOutputDeviceID,
            scope: kAudioDevicePropertyScopeOutput,
            muted: muted
        )
    }

    // MARK: - Global Mic Mute

    public func toggleGlobalMicMute() {
        setGlobalMicMuted(!state.isMicMuted, showHUD: true)
    }

    public func setGlobalMicMuted(_ muted: Bool, showHUD: Bool) {
        let inputID = CoreAudioHAL.defaultDevice(isInput: true)
        guard inputID != 0 else {
            if showHUD {
                HUDController.shared.show(symbol: "mic.slash", title: "No Microphone", subtitle: "No active input device")
            }
            return
        }

        let muteSupported = CoreAudioHAL.setMute(deviceID: inputID, scope: kAudioDevicePropertyScopeInput, muted: muted)
        if !muteSupported {
            // Scalar volume fallback for USB / aggregate mics that omit kAudioDevicePropertyMute
            if muted {
                if let currentVol = CoreAudioHAL.getVolume(deviceID: inputID, scope: kAudioDevicePropertyScopeInput), currentVol > 0.01 {
                    savedInputVolumeByDevice[inputID] = currentVol
                }
                _ = CoreAudioHAL.setVolume(deviceID: inputID, scope: kAudioDevicePropertyScopeInput, value: 0.0)
            } else {
                let restore = savedInputVolumeByDevice[inputID] ?? 0.8
                _ = CoreAudioHAL.setVolume(deviceID: inputID, scope: kAudioDevicePropertyScopeInput, value: restore)
            }
        }

        state.isMicMuted = muted
        updateMicMenuBarIcon()

        if showHUD {
            let inputName = CoreAudioHAL.deviceName(inputID) ?? "Microphone"
            HUDController.shared.show(
                symbol: muted ? "mic.slash.fill" : "mic.fill",
                title: muted ? "Microphone Muted" : "Microphone Live",
                subtitle: inputName
            )
        }
    }

    // MARK: - Bluetooth Mic Lock (AirPods HFP/SCO Fix)

    public func setBluetoothMicLockEnabled(_ enabled: Bool) {
        state.bluetoothMicLockEnabled = enabled
        if enabled && state.preferredInputDeviceUID.isEmpty {
            if let fallback = state.nonBluetoothInputDevices.first {
                state.preferredInputDeviceUID = fallback.uid
            }
        }
        persistConfig()
        enforceBluetoothMicLockIfNeeded(showHUD: false)
    }

    public func setPreferredInputDeviceUID(_ uid: String) {
        state.preferredInputDeviceUID = uid
        persistConfig()
        enforceBluetoothMicLockIfNeeded(showHUD: false)
    }

    private func enforceBluetoothMicLockIfNeeded(showHUD: Bool) {
        guard state.bluetoothMicLockEnabled, !state.preferredInputDeviceUID.isEmpty else { return }
        let currentID = CoreAudioHAL.defaultDevice(isInput: true)
        guard currentID != 0 else { return }

        let transport = CoreAudioHAL.transportType(currentID)
        let isBT = transport == kAudioDeviceTransportTypeBluetooth
            || transport == kAudioDeviceTransportTypeBluetoothLE
        guard isBT else { return }

        let btName = CoreAudioHAL.deviceName(currentID) ?? "Bluetooth Mic"
        guard let preferred = state.inputDevices.first(where: { $0.uid == state.preferredInputDeviceUID }),
              preferred.id != currentID else {
            return
        }

        if CoreAudioHAL.setDefaultDevice(preferred.id, isInput: true) {
            state.defaultInputDeviceID = preferred.id
            if state.isMicMuted {
                setGlobalMicMuted(true, showHUD: false)
            }
            state.lastBluetoothLockEvent = "Blocked \(btName) → kept \(preferred.name)"
            if showHUD && Date().timeIntervalSince(lastBluetoothToastDate) > 1.5 {
                lastBluetoothToastDate = Date()
                HUDController.shared.show(
                    symbol: "mic.badge.plus",
                    title: "Bluetooth Mic Locked",
                    subtitle: "Kept \(preferred.name) (blocked \(btName))",
                    duration: 1.6
                )
            }
        }
    }

    // MARK: - Optional Mic Menu Bar Icon

    public func setShowMicMenuBarIcon(_ show: Bool) {
        state.showMicMenuBarIcon = show
        persistConfig()
        syncMicMenuBarItem()
    }

    private func syncMicMenuBarItem() {
        if state.showMicMenuBarIcon {
            if micStatusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
                let target = AudioStatusBarTarget { [weak self] in
                    self?.toggleGlobalMicMute()
                }
                item.button?.target = target
                item.button?.action = #selector(AudioStatusBarTarget.handleClick(_:))
                micStatusTarget = target
                micStatusItem = item
            }
            updateMicMenuBarIcon()
        } else {
            removeMicMenuBarItem()
        }
    }

    private func updateMicMenuBarIcon() {
        guard let button = micStatusItem?.button else { return }
        let symbol = state.isMicMuted ? "mic.slash.fill" : "mic.fill"
        let desc = state.isMicMuted ? "Microphone Muted (Click to Unmute)" : "Microphone Live (Click to Mute)"
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: desc)
        button.toolTip = desc
        button.contentTintColor = state.isMicMuted ? .systemRed : nil
    }

    private func removeMicMenuBarItem() {
        if let item = micStatusItem {
            NSStatusBar.system.removeStatusItem(item)
            micStatusItem = nil
            micStatusTarget = nil
        }
    }

    // MARK: - CoreAudio Process Tap Per-App Mixer

    public func setPerAppMixerEnabled(_ enabled: Bool) {
        state.perAppMixerEnabled = enabled
        if !enabled {
            state.audioCapturePermissionWarning = nil
        }
        persistConfig()
        reconcilePerAppTaps()
    }

    public func refreshActiveAudioApps() {
        let rawProcesses = CoreAudioHAL.listAudioProcesses()
        let runningAppsByPID: [pid_t: NSRunningApplication] = Dictionary(
            uniqueKeysWithValues: NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0) }
        )

        var seenKeys = Set<String>()
        var list: [ActiveAudioApp] = []

        for proc in rawProcesses {
            let runningApp = runningAppsByPID[proc.pid]
            let resolvedBundleID = proc.bundleID ?? runningApp?.bundleIdentifier
            let key = resolvedBundleID ?? "pid:\(proc.pid)"
            // Include apps currently outputting audio OR already tapped by Rig
            let isAlreadyTapped = tapSessions[key] != nil
            guard proc.isRunningOutput || isAlreadyTapped else { continue }
            guard seenKeys.insert(key).inserted else { continue }

            let displayName = runningApp?.localizedName
                ?? resolvedBundleID?.split(separator: ".").last.map(String.init)
                ?? "Process \(proc.pid)"

            if let icon = runningApp?.icon {
                appIconCache[key] = icon
            }

            let profile = config.appProfiles[key] ?? AudioAppProfile()
            list.append(ActiveAudioApp(
                id: key,
                pid: proc.pid,
                processObjectID: proc.objectID,
                name: displayName,
                bundleID: resolvedBundleID,
                isRunningOutput: proc.isRunningOutput,
                profile: profile,
                isTapped: isAlreadyTapped
            ))
        }

        list.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        state.activeApps = list
        reconcilePerAppTaps()
    }

    public func icon(for appKey: String) -> NSImage? {
        appIconCache[appKey]
    }

    public func updateAppProfile(appID: String, mutate: (inout AudioAppProfile) -> Void) {
        var profile = config.appProfiles[appID] ?? AudioAppProfile()
        mutate(&profile)
        config.appProfiles[appID] = profile

        if !profile.isDefault && !state.perAppMixerEnabled {
            state.perAppMixerEnabled = true
        }

        if let idx = state.activeApps.firstIndex(where: { $0.id == appID }) {
            state.activeApps[idx].profile = profile
        }
        persistConfig()

        if let session = tapSessions[appID] {
            let desiredOutput = resolvedOutputUID(for: profile)
            if desiredOutput != session.targetOutputUID || profile.isDefault {
                reconcilePerAppTaps()
            } else {
                session.update(profile: profile)
            }
        } else {
            reconcilePerAppTaps()
        }
    }

    public func resetAppEQ(appID: String) {
        updateAppProfile(appID: appID) { profile in
            profile.bassDB = 0
            profile.midDB = 0
            profile.trebleDB = 0
        }
    }

    private func resolvedOutputUID(for profile: AudioAppProfile) -> String? {
        if let customUID = profile.outputDeviceUID,
           !customUID.isEmpty,
           state.outputDevices.contains(where: { $0.uid == customUID }) {
            return customUID
        }
        return state.defaultOutputDevice?.uid
    }

    private func reconcilePerAppTaps() {
        guard state.perAppMixerEnabled else {
            for task in silenceCheckTasks.values { task.cancel() }
            silenceCheckTasks.removeAll()
            for session in tapSessions.values { session.stop() }
            tapSessions.removeAll()
            for idx in state.activeApps.indices {
                state.activeApps[idx].isTapped = false
            }
            return
        }

        let activeByKey = Dictionary(uniqueKeysWithValues: state.activeApps.map { ($0.id, $0) })

        // Tear down taps for apps that exited or returned to flat/default settings
        for (key, session) in Array(tapSessions) {
            guard let app = activeByKey[key], !app.profile.isDefault else {
                silenceCheckTasks.removeValue(forKey: key)?.cancel()
                session.stop()
                tapSessions.removeValue(forKey: key)
                continue
            }
            if session.processObjectID != app.processObjectID
                || session.targetOutputUID != (resolvedOutputUID(for: app.profile) ?? "") {
                silenceCheckTasks.removeValue(forKey: key)?.cancel()
                session.stop()
                tapSessions.removeValue(forKey: key)
            }
        }

        // Create or update taps for apps with non-default volume, mute, EQ, or routing
        for idx in state.activeApps.indices {
            let app = state.activeApps[idx]
            guard !app.profile.isDefault else {
                state.activeApps[idx].isTapped = false
                continue
            }

            if let existing = tapSessions[app.id] {
                existing.update(profile: app.profile)
                state.activeApps[idx].isTapped = true
                continue
            }

            guard let targetUID = resolvedOutputUID(for: app.profile) else {
                state.activeApps[idx].isTapped = false
                continue
            }

            do {
                let session = try ProcessAudioTapSession(
                    appKey: app.id,
                    pid: app.pid,
                    processObjectID: app.processObjectID,
                    targetOutputUID: targetUID,
                    profile: app.profile
                )
                tapSessions[app.id] = session
                state.activeApps[idx].isTapped = true
                scheduleSilencePermissionCheck(appKey: app.id, session: session)
            } catch {
                state.activeApps[idx].isTapped = false
                state.audioCapturePermissionWarning = error.localizedDescription
                moduleContext?.permissionCenter.markAudioCaptureGranted(false)
            }
        }
    }

    private func scheduleSilencePermissionCheck(appKey: String, session: ProcessAudioTapSession) {
        silenceCheckTasks[appKey]?.cancel()
        silenceCheckTasks[appKey] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1600))
            guard !Task.isCancelled, let self else { return }
            guard self.tapSessions[appKey] === session else { return }
            let telemetry = session.dsp.telemetry()
            if telemetry.nonSilent > 0 {
                self.state.audioCapturePermissionWarning = nil
                self.moduleContext?.permissionCenter.markAudioCaptureGranted(true)
            } else if telemetry.callbacks > 15,
                      let app = self.state.activeApps.first(where: { $0.id == appKey }),
                      app.isRunningOutput,
                      !app.profile.isMuted {
                self.state.audioCapturePermissionWarning =
                    "Audio tap is receiving silence. Grant System Audio Recording permission in System Settings, then toggle Per-App Mixer off and on."
                self.moduleContext?.permissionCenter.markAudioCaptureGranted(false)
            }
        }
    }

    // MARK: - Views

    public func makeSettingsView(context: ModuleContext) -> AnyView {
        AnyView(AudioControlSettingsView(module: self, state: state, context: context))
    }

    public func makeControlCenterSection(context: ModuleContext) -> AnyView? {
        AnyView(AudioControlCenterSection(module: self, state: state, context: context))
    }
}

// MARK: - Control Center View

private struct AudioControlCenterSection: View {
    let module: AudioControlModule
    let state: AudioControlState
    let context: ModuleContext

    var body: some View {
        GroupedSection {
            // Master Output Switcher & Volume
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: state.masterMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .foregroundStyle(state.masterMuted ? .secondary : .primary)
                        .frame(width: 16)
                        .onTapGesture { module.setMasterMuted(!state.masterMuted) }

                    Picker("Output", selection: Binding(
                        get: { state.defaultOutputDeviceID },
                        set: { module.selectOutputDevice($0) }
                    )) {
                        ForEach(state.outputDevices) { dev in
                            Text(dev.name).tag(dev.id)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)

                    Text("\(Int(round(state.masterVolume * 100)))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .trailing)
                }

                Slider(
                    value: Binding(
                        get: { state.masterVolume },
                        set: { module.setMasterVolume($0) }
                    ),
                    in: 0...1
                )
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            InsetDivider()

            // Global Mic Mute Row
            SettingsRow(
                "Microphone",
                subtitle: micSubtitle
            ) {
                Button {
                    module.toggleGlobalMicMute()
                } label: {
                    Label(state.isMicMuted ? "Muted" : "Live", systemImage: state.isMicMuted ? "mic.slash.fill" : "mic.fill")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.borderedProminent)
                .tint(state.isMicMuted ? .red : .accentColor)
                .controlSize(.small)
            }

            if let warning = state.audioCapturePermissionWarning {
                InsetDivider()
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(warning)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Button("Grant") {
                        context.permissionCenter.request(.audioCapture)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }

            // Active Apps Quick Mixer
            if !state.activeApps.isEmpty {
                InsetDivider()
                VStack(spacing: 6) {
                    ForEach(state.activeApps.prefix(4)) { app in
                        HStack(spacing: 8) {
                            if let icon = module.icon(for: app.id) {
                                Image(nsImage: icon)
                                    .resizable()
                                    .frame(width: 16, height: 16)
                            } else {
                                Image(systemName: "app.fill")
                                    .frame(width: 16, height: 16)
                                    .foregroundStyle(.secondary)
                            }

                            Text(app.name)
                                .font(.caption)
                                .lineLimit(1)
                                .frame(width: 74, alignment: .leading)

                            Button {
                                module.updateAppProfile(appID: app.id) { $0.isMuted.toggle() }
                            } label: {
                                Image(systemName: app.profile.isMuted ? "speaker.slash.fill" : "speaker.wave.1.fill")
                                    .font(.caption2)
                                    .foregroundStyle(app.profile.isMuted ? .red : .secondary)
                            }
                            .buttonStyle(.borderless)

                            Slider(
                                value: Binding(
                                    get: { app.profile.volume },
                                    set: { newVal in
                                        module.updateAppProfile(appID: app.id) {
                                            $0.volume = newVal
                                            if newVal > 0.01 { $0.isMuted = false }
                                        }
                                    }
                                ),
                                in: 0...2
                            )
                            .controlSize(.mini)

                            Text("\(Int(round(app.profile.volume * 100)))%")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 34, alignment: .trailing)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
        }
    }

    private var micSubtitle: String {
        let current = state.defaultInputDevice?.name ?? "No Input"
        if state.bluetoothMicLockEnabled, let locked = state.preferredInputDeviceName {
            return "\(current) · Locked to \(locked)"
        }
        return current
    }
}

// MARK: - Settings View

private struct AudioControlSettingsView: View {
    let module: AudioControlModule
    let state: AudioControlState
    let context: ModuleContext

    @State private var expandedEQAppIDs: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let warning = state.audioCapturePermissionWarning {
                GroupedSection {
                    HStack(alignment: .center, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("System Audio Recording Permission Needed")
                                .font(.subheadline.weight(.medium))
                            Text(warning)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Open Settings") {
                            context.permissionCenter.request(.audioCapture)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }

            // Global Microphone Section
            GroupedSection("Global Microphone") {
                SettingsRow(
                    "Microphone Status",
                    subtitle: state.defaultInputDevice?.name ?? "No input device connected"
                ) {
                    HStack(spacing: 8) {
                        StatusBadge(state.isMicMuted ? "Muted" : "Live", color: state.isMicMuted ? .red : .green)
                        Button(state.isMicMuted ? "Unmute" : "Mute") {
                            module.toggleGlobalMicMute()
                        }
                        .controlSize(.small)
                    }
                }

                InsetDivider()

                SettingsRow("Global Mic Mute Shortcut", subtitle: "Works system-wide without Accessibility permission.") {
                    KeycapRecorder(
                        spec: Binding(
                            get: { context.configStore.hotkey(for: "audioControl.toggleMicMute") },
                            set: { context.hotkeyRegistry.updateShortcut($0, for: "audioControl.toggleMicMute") }
                        ),
                        host: context.host,
                        conflictText: context.hotkeyRegistry.conflictDescription(for: "audioControl.toggleMicMute")
                    )
                }

                InsetDivider()

                SettingsRow("Menu Bar Mic Icon", subtitle: "Show a quick mute/unmute microphone indicator in the menu bar.") {
                    Toggle("", isOn: Binding(
                        get: { state.showMicMenuBarIcon },
                        set: { module.setShowMicMenuBarIcon($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }

            // Bluetooth Mic Lock Section
            GroupedSection("Bluetooth Mic Lock (AirPods HFP Fix)") {
                SettingsRow(
                    "Lock Preferred Microphone",
                    subtitle: "Immediately switch input back whenever macOS switches to a Bluetooth headset mic, preserving high-quality A2DP audio."
                ) {
                    Toggle("", isOn: Binding(
                        get: { state.bluetoothMicLockEnabled },
                        set: { module.setBluetoothMicLockEnabled($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                InsetDivider()

                SettingsRow(
                    "Preferred Microphone",
                    subtitle: state.lastBluetoothLockEvent ?? "Choose your built-in or USB microphone."
                ) {
                    Picker("", selection: Binding(
                        get: { state.preferredInputDeviceUID },
                        set: { module.setPreferredInputDeviceUID($0) }
                    )) {
                        Text("None").tag("")
                        ForEach(state.nonBluetoothInputDevices) { device in
                            Text(device.name).tag(device.uid)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 210)
                }
            }

            // Per-App Audio Mixer & EQ
            GroupedSection("Per-App Audio Mixer & 3-Band EQ") {
                SettingsRow(
                    "Enable Per-App Audio Tapping",
                    subtitle: "Adjust per-app volume up to 200%, 3-band EQ, and output routing via CoreAudio Process Taps."
                ) {
                    HStack(spacing: 8) {
                        if !context.permissionCenter.audioCaptureGranted {
                            Button("Permissions…") {
                                context.permissionCenter.request(.audioCapture)
                            }
                            .controlSize(.small)
                        }
                        Toggle("", isOn: Binding(
                            get: { state.perAppMixerEnabled },
                            set: { module.setPerAppMixerEnabled($0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                }

                InsetDivider()

                if state.activeApps.isEmpty {
                    SettingsRow(
                        "No apps currently playing audio",
                        subtitle: "Start playback in Safari, Music, Spotify, or any app to see per-app controls here."
                    ) {
                        Button("Refresh") {
                            module.refreshActiveAudioApps()
                        }
                        .controlSize(.small)
                    }
                } else {
                    ForEach(Array(state.activeApps.enumerated()), id: \.element.id) { idx, app in
                        if idx > 0 { InsetDivider() }
                        AppMixerSettingsRow(
                            app: app,
                            icon: module.icon(for: app.id),
                            outputDevices: state.outputDevices,
                            isEQExpanded: expandedEQAppIDs.contains(app.id),
                            onToggleEQ: {
                                if expandedEQAppIDs.contains(app.id) {
                                    expandedEQAppIDs.remove(app.id)
                                } else {
                                    expandedEQAppIDs.insert(app.id)
                                }
                            },
                            onMutate: { mutate in
                                module.updateAppProfile(appID: app.id, mutate: mutate)
                            },
                            onResetEQ: {
                                module.resetAppEQ(appID: app.id)
                            }
                        )
                    }
                }
            }
        }
        .onAppear {
            module.refreshDevicesAndLevels()
            module.refreshActiveAudioApps()
        }
    }
}

private struct AppMixerSettingsRow: View {
    let app: ActiveAudioApp
    let icon: NSImage?
    let outputDevices: [AudioDeviceInfo]
    let isEQExpanded: Bool
    let onToggleEQ: () -> Void
    let onMutate: ((inout AudioAppProfile) -> Void) -> Void
    let onResetEQ: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if let icon {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 22, height: 22)
                } else {
                    Image(systemName: "app.fill")
                        .frame(width: 22, height: 22)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(app.name)
                            .font(.body)
                            .lineLimit(1)
                        if app.isTapped {
                            StatusBadge("Tapped", color: .accentColor)
                        }
                    }
                    if let bid = app.bundleID {
                        Text(bid)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                Button {
                    onMutate { $0.isMuted.toggle() }
                } label: {
                    Image(systemName: app.profile.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .foregroundStyle(app.profile.isMuted ? .red : .primary)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Slider(
                    value: Binding(
                        get: { app.profile.volume },
                        set: { newVal in
                            onMutate {
                                $0.volume = newVal
                                if newVal > 0.01 { $0.isMuted = false }
                            }
                        }
                    ),
                    in: 0...2
                )
                .frame(width: 115)

                Text("\(Int(round(app.profile.volume * 100)))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 38, alignment: .trailing)

                Button(isEQExpanded ? "Hide EQ" : "EQ & Route") {
                    onToggleEQ()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if isEQExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Output Device")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("", selection: Binding(
                            get: { app.profile.outputDeviceUID ?? "" },
                            set: { uid in
                                onMutate { $0.outputDeviceUID = uid.isEmpty ? nil : uid }
                            }
                        )) {
                            Text("System Default").tag("")
                            ForEach(outputDevices) { dev in
                                Text(dev.name).tag(dev.uid)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 210)
                    }

                    eqBandSlider(label: "Bass (120 Hz)", value: app.profile.bassDB) { v in
                        onMutate { $0.bassDB = v }
                    }
                    eqBandSlider(label: "Mid (1 kHz)", value: app.profile.midDB) { v in
                        onMutate { $0.midDB = v }
                    }
                    eqBandSlider(label: "Treble (8 kHz)", value: app.profile.trebleDB) { v in
                        onMutate { $0.trebleDB = v }
                    }

                    HStack {
                        Spacer()
                        Button("Reset EQ") {
                            onResetEQ()
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }
                }
                .padding(10)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func eqBandSlider(label: String, value: Double, onChange: @escaping @MainActor (Double) -> Void) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 92, alignment: .leading)
            Slider(
                value: Binding(get: { value }, set: { onChange($0) }),
                in: -12...12,
                step: 0.5
            )
            .controlSize(.mini)
            Text(String(format: "%+.1f dB", value))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 54, alignment: .trailing)
        }
    }
}
