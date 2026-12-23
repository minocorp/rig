import AudioToolbox
import CoreAudio
import CoreKit
import Foundation

/// Synchronous CoreAudio HAL calls. Each one is a round trip to coreaudiod that can stall
/// on a waking Bluetooth, AirPlay or virtual device, so they run only on the module's work
/// queue (through `rt.blocking`), never on the main actor (A1, §3.2).
enum CoreAudioHAL {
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
            let name = deviceName(deviceID) ?? String(localized: "Audio Device")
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

    static func listAudioProcesses() -> [AudioProcessSnapshot] {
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
        var result: [AudioProcessSnapshot] = []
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

            result.append(AudioProcessSnapshot(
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

    static func isBluetooth(_ transport: UInt32) -> Bool {
        transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    /// Devices, defaults and levels in one pass, for the main actor to publish.
    static func readSnapshot() -> AudioHardwareSnapshot {
        let devices = listDevices()
        let output = defaultDevice(isInput: false)
        let input = defaultDevice(isInput: true)
        var snapshot = AudioHardwareSnapshot(devices: devices, defaultOutputID: output, defaultInputID: input)
        if output != 0 {
            snapshot.outputVolume = getVolume(deviceID: output, scope: kAudioDevicePropertyScopeOutput)
            snapshot.outputMuted = getMute(deviceID: output, scope: kAudioDevicePropertyScopeOutput)
        }
        if input != 0 {
            snapshot.inputMuted = getMute(deviceID: input, scope: kAudioDevicePropertyScopeInput)
            if snapshot.inputMuted == nil {
                snapshot.inputVolume = getVolume(deviceID: input, scope: kAudioDevicePropertyScopeInput)
            }
        }
        return snapshot
    }

    /// Bluetooth mic lock: when the default input is a Bluetooth device, switch it back to
    /// `preferredID`. Returns the blocked device's name when it switched.
    static func enforceMicLock(preferredID: AudioDeviceID) -> String? {
        let currentID = defaultDevice(isInput: true)
        guard currentID != 0, currentID != preferredID, isBluetooth(transportType(currentID)) else { return nil }
        let blockedName = deviceName(currentID) ?? String(localized: "Bluetooth Mic")
        guard setDefaultDevice(preferredID, isInput: true) else { return nil }
        return blockedName
    }
}

/// A process the HAL knows about (`kAudioHardwarePropertyProcessObjectList`).
struct AudioProcessSnapshot: Equatable, Sendable {
    let objectID: AudioObjectID
    let pid: pid_t
    let bundleID: String?
    let isRunningOutput: Bool
}

/// What `CoreAudioHAL.readSnapshot()` read.
struct AudioHardwareSnapshot: Equatable, Sendable {
    var devices: [AudioDeviceInfo]
    var defaultOutputID: AudioDeviceID
    var defaultInputID: AudioDeviceID
    var outputVolume: Float?
    var outputMuted: Bool?
    var inputMuted: Bool?
    var inputVolume: Float?

    var isMicMuted: Bool? {
        if let inputMuted { return inputMuted }
        if let inputVolume { return inputVolume <= 0.001 }
        return nil
    }
}

/// The HAL property listeners on the system object. They are added and removed on the
/// work queue (both are HAL round trips); the callbacks run on their own serial queue and
/// only hop to the main actor.
final class AudioHardwareListeners: @unchecked Sendable {
    // Touched only on the module's serial work queue.
    private var installed: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private let callbackQueue: DispatchQueue

    init(moduleID: String) {
        callbackQueue = DispatchQueue(label: RigQueueLabel.module(moduleID, "hal-events"), qos: .userInitiated)
    }

    static let selectors: [AudioObjectPropertySelector] = [
        kAudioHardwarePropertyDevices,
        kAudioHardwarePropertyDefaultOutputDevice,
        kAudioHardwarePropertyDefaultInputDevice,
        kAudioHardwarePropertyProcessObjectList
    ]

    /// Returns how many listeners are installed.
    @discardableResult
    func install(_ onChange: @escaping @Sendable (AudioObjectPropertySelector) -> Void) -> Int {
        #if DEBUG
        dispatchPrecondition(condition: .notOnQueue(.main))
        #endif
        removeAll()
        let system = AudioObjectID(kAudioObjectSystemObject)
        for selector in Self.selectors {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let block: AudioObjectPropertyListenerBlock = { _, _ in
                onChange(selector)
            }
            if AudioObjectAddPropertyListenerBlock(system, &address, callbackQueue, block) == noErr {
                installed.append((address, block))
            }
        }
        return installed.count
    }

    func removeAll() {
        #if DEBUG
        dispatchPrecondition(condition: .notOnQueue(.main))
        #endif
        let system = AudioObjectID(kAudioObjectSystemObject)
        for (address, block) in installed {
            var mutable = address
            _ = AudioObjectRemovePropertyListenerBlock(system, &mutable, callbackQueue, block)
        }
        installed.removeAll()
    }
}

/// Mutes the default input. Devices without a mute control are muted by volume, and the
/// volume they had is restored on unmute. Confined to the work queue.
final class MicMuteController: @unchecked Sendable {
    // Touched only on the module's serial work queue.
    private var savedInputVolumeByDevice: [AudioDeviceID: Float] = [:]

    struct Outcome: Sendable, Equatable {
        let inputName: String
    }

    /// nil when there is no input device.
    func setMuted(_ muted: Bool) -> Outcome? {
        #if DEBUG
        dispatchPrecondition(condition: .notOnQueue(.main))
        #endif
        let inputID = CoreAudioHAL.defaultDevice(isInput: true)
        guard inputID != 0 else { return nil }
        let muteSupported = CoreAudioHAL.setMute(deviceID: inputID, scope: kAudioDevicePropertyScopeInput, muted: muted)
        if !muteSupported {
            if muted {
                if let current = CoreAudioHAL.getVolume(deviceID: inputID, scope: kAudioDevicePropertyScopeInput), current > 0.01 {
                    savedInputVolumeByDevice[inputID] = current
                }
                _ = CoreAudioHAL.setVolume(deviceID: inputID, scope: kAudioDevicePropertyScopeInput, value: 0.0)
            } else {
                let restore = savedInputVolumeByDevice[inputID] ?? 0.8
                _ = CoreAudioHAL.setVolume(deviceID: inputID, scope: kAudioDevicePropertyScopeInput, value: restore)
            }
        }
        return Outcome(inputName: CoreAudioHAL.deviceName(inputID) ?? String(localized: "Microphone"))
    }
}
