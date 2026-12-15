import CoreAudio
import CoreMediaIO
import Foundation

/// Tells when an app starts recording from a microphone or using a camera.
///
/// On macOS 27 the restriction that hides icons also hides the menu bar capsule that names
/// the app recording (the dot in the screen corner stays; Hidden Bar #432, #437). The module
/// shows the icons again when capture starts, so the capsule is never hidden by Rig.
///
/// It reads the state the recording indicators use, for every process, without the
/// microphone or camera permission: each audio process's "is running input" and each
/// camera's "running somewhere". Screen recording has no public equivalent.
///
/// A process's "is running input" doesn't notify when it changes (measured on 27.2), so an
/// audio device starting or stopping anywhere triggers the read too. That also fires for
/// playback, which only causes a read.
@MainActor
final class CaptureActivityMonitor {
    /// Called on the main actor when capture goes from off to on.
    var onStart: (() -> Void)?
    private(set) var isActive = false

    private var processes: [AudioObjectID] = []
    private var audioDevices: [AudioObjectID] = []
    private var cameras: [CMIOObjectID] = []
    private var isRunning = false
    private let token: Int

    private static var nextToken = 0
    private static var live: [Int: Weak] = [:]

    private final class Weak {
        weak var monitor: CaptureActivityMonitor?
        init(_ monitor: CaptureActivityMonitor) { self.monitor = monitor }
    }

    // The C listener API matches a removal by function and client data. The client data
    // is a token, not a pointer, so a callback still in flight after stop finds nothing.
    private static let audioListener: AudioObjectPropertyListenerProc = { _, _, _, clientData in
        CaptureActivityMonitor.post(Int(bitPattern: clientData))
        return noErr
    }

    private static let cameraListener: CMIOObjectPropertyListenerProc = { _, _, _, clientData in
        CaptureActivityMonitor.post(Int(bitPattern: clientData))
        return noErr
    }

    /// Runs on a CoreAudio or CoreMediaIO thread.
    nonisolated private static func post(_ token: Int) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                live[token]?.monitor?.devicesDidChange()
            }
        }
    }

    init() {
        Self.nextToken += 1
        token = Self.nextToken
    }

    private var clientData: UnsafeMutableRawPointer? { UnsafeMutableRawPointer(bitPattern: token) }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        Self.live[token] = Weak(self)
        for selector in Self.systemSelectors {
            var address = Self.audioAddress(selector)
            AudioObjectAddPropertyListener(AudioObjectID(kAudioObjectSystemObject), &address, Self.audioListener, clientData)
        }
        var cameraList = Self.cameraAddress(CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices))
        CMIOObjectAddPropertyListener(CMIOObjectID(kCMIOObjectSystemObject), &cameraList, Self.cameraListener, clientData)
        track()
        isActive = readIsActive()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        untrack()
        for selector in Self.systemSelectors {
            var address = Self.audioAddress(selector)
            AudioObjectRemovePropertyListener(AudioObjectID(kAudioObjectSystemObject), &address, Self.audioListener, clientData)
        }
        var cameraList = Self.cameraAddress(CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices))
        CMIOObjectRemovePropertyListener(CMIOObjectID(kCMIOObjectSystemObject), &cameraList, Self.cameraListener, clientData)
        Self.live[token] = nil
        isActive = false
    }

    /// Processes and cameras come and go, so every change listens to the current set again.
    private func devicesDidChange() {
        guard isRunning else { return }
        untrack()
        track()
        let active = readIsActive()
        let started = active && !isActive
        isActive = active
        if started { onStart?() }
    }

    private func readIsActive() -> Bool {
        processes.contains { Self.audioFlag(kAudioProcessPropertyIsRunningInput, of: $0) }
            || cameras.contains { Self.cameraIsRunning($0) }
    }

    private static let systemSelectors = [kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyDevices]

    private func track() {
        processes = Self.audioObjects(kAudioHardwarePropertyProcessObjectList)
        var running = Self.audioAddress(kAudioProcessPropertyIsRunningInput)
        for process in processes {
            AudioObjectAddPropertyListener(process, &running, Self.audioListener, clientData)
        }
        audioDevices = Self.audioObjects(kAudioHardwarePropertyDevices)
        var deviceRunning = Self.audioAddress(kAudioDevicePropertyDeviceIsRunningSomewhere)
        for device in audioDevices {
            AudioObjectAddPropertyListener(device, &deviceRunning, Self.audioListener, clientData)
        }
        cameras = Self.cameraDevices()
        var cameraRunning = Self.cameraAddress(CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere))
        for camera in cameras {
            CMIOObjectAddPropertyListener(camera, &cameraRunning, Self.cameraListener, clientData)
        }
    }

    /// Removing a listener from an object that has gone away fails harmlessly.
    private func untrack() {
        var running = Self.audioAddress(kAudioProcessPropertyIsRunningInput)
        for process in processes {
            AudioObjectRemovePropertyListener(process, &running, Self.audioListener, clientData)
        }
        var deviceRunning = Self.audioAddress(kAudioDevicePropertyDeviceIsRunningSomewhere)
        for device in audioDevices {
            AudioObjectRemovePropertyListener(device, &deviceRunning, Self.audioListener, clientData)
        }
        var cameraRunning = Self.cameraAddress(CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere))
        for camera in cameras {
            CMIOObjectRemovePropertyListener(camera, &cameraRunning, Self.cameraListener, clientData)
        }
        processes = []
        audioDevices = []
        cameras = []
    }

    // MARK: - CoreAudio

    private static func audioAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func audioObjects(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = audioAddress(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func audioFlag(_ selector: AudioObjectPropertySelector, of object: AudioObjectID) -> Bool {
        var address = audioAddress(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr && value != 0
    }

    // MARK: - CoreMediaIO

    private static func cameraAddress(_ selector: CMIOObjectPropertySelector) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(
            mSelector: selector,
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
    }

    private static func cameraDevices() -> [CMIOObjectID] {
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var address = cameraAddress(CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices))
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size))
    }

    private static func cameraIsRunning(_ device: CMIOObjectID) -> Bool {
        var address = cameraAddress(CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere))
        var value: UInt32 = 0
        var used: UInt32 = 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        return CMIOObjectGetPropertyData(device, &address, 0, nil, size, &used, &value) == noErr && value != 0
    }
}
