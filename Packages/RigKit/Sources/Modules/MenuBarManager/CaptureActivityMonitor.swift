import CoreAudio
import CoreKit
import CoreMediaIO
import Foundation
import Synchronization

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
///
/// Every HAL and CoreMediaIO call runs on the module's work queue (§3.2, M13); the main
/// actor only learns the result.
@MainActor
final class CaptureActivityMonitor {
    /// Called on the main actor when capture goes from off to on.
    var onStart: (() -> Void)?
    private(set) var isActive = false

    private let probe = CaptureActivityProbe()
    private weak var runtime: ModuleRuntime?
    private var workQueue: DispatchQueue?
    private var isRunning = false

    func start(_ rt: ModuleRuntime) {
        guard !isRunning else { return }
        isRunning = true
        runtime = rt
        workQueue = rt.workQueue
        let probe = probe
        CaptureActivityProbe.setCallback(token: probe.token) { [weak self] in
            Task { @MainActor [weak self] in self?.devicesDidChange() }
        }
        rt.task("capture.start") { [weak self] in
            let active = (try? await rt.blocking("capture.start", timeout: .seconds(3)) { probe.start() }) ?? false
            guard let self, self.isRunning else { return }
            self.isActive = active
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        isActive = false
        CaptureActivityProbe.setCallback(token: probe.token, nil)
        // The runtime may already be closing; its work queue still runs this, off main.
        let probe = probe
        workQueue?.async { probe.stop() }
        runtime = nil
    }

    /// Processes and cameras come and go, so every change listens to the current set again.
    private func devicesDidChange() {
        guard isRunning, let rt = runtime, rt.isOpen else { return }
        let probe = probe
        rt.task("capture.refresh") { [weak self] in
            guard let active = try? await rt.blocking("capture.refresh", timeout: .seconds(3), coalesce: true, { probe.refresh() }) else {
                return
            }
            guard let self, self.isRunning else { return }
            let started = active && !self.isActive
            self.isActive = active
            if started { self.onStart?() }
        }
    }
}

/// The HAL side of `CaptureActivityMonitor`. Only ever called on the module's serial work
/// queue; the lock makes that safe to state, not contended.
final class CaptureActivityProbe: Sendable {
    private struct Tracked {
        var listening = false
        var processes: [AudioObjectID] = []
        var audioDevices: [AudioObjectID] = []
        var cameras: [CMIOObjectID] = []
    }

    let token: Int
    private let tracked = Mutex(Tracked())

    private static let nextToken = Mutex(0)
    private static let callbacks = Mutex<[Int: @Sendable () -> Void]>([:])

    init() {
        token = Self.nextToken.withLock { value -> Int in
            value += 1
            return value
        }
    }

    static func setCallback(token: Int, _ callback: (@Sendable () -> Void)?) {
        callbacks.withLock { $0[token] = callback }
    }

    // The C listener API matches a removal by function and client data. The client data
    // is a token, not a pointer, so a callback still in flight after stop finds nothing.
    private static let audioListener: AudioObjectPropertyListenerProc = { _, _, _, clientData in
        CaptureActivityProbe.post(Int(bitPattern: clientData))
        return noErr
    }

    private static let cameraListener: CMIOObjectPropertyListenerProc = { _, _, _, clientData in
        CaptureActivityProbe.post(Int(bitPattern: clientData))
        return noErr
    }

    /// Runs on a CoreAudio or CoreMediaIO thread.
    private static func post(_ token: Int) {
        let callback = callbacks.withLock { $0[token] }
        callback?()
    }

    private var clientData: UnsafeMutableRawPointer? { UnsafeMutableRawPointer(bitPattern: token) }

    /// Starts listening; returns whether anything captures now.
    func start() -> Bool {
        tracked.withLock { state -> Bool in
            if !state.listening {
                state.listening = true
                for selector in Self.systemSelectors {
                    var address = Self.audioAddress(selector)
                    AudioObjectAddPropertyListener(AudioObjectID(kAudioObjectSystemObject), &address, Self.audioListener, clientData)
                }
                var cameraList = Self.cameraAddress(CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices))
                CMIOObjectAddPropertyListener(CMIOObjectID(kCMIOObjectSystemObject), &cameraList, Self.cameraListener, clientData)
            }
            untrack(&state)
            track(&state)
            return isActive(state)
        }
    }

    /// Listens to the current processes and devices again; returns whether anything captures.
    func refresh() -> Bool {
        tracked.withLock { state -> Bool in
            guard state.listening else { return false }
            untrack(&state)
            track(&state)
            return isActive(state)
        }
    }

    func stop() {
        tracked.withLock { state in
            guard state.listening else { return }
            state.listening = false
            untrack(&state)
            for selector in Self.systemSelectors {
                var address = Self.audioAddress(selector)
                AudioObjectRemovePropertyListener(AudioObjectID(kAudioObjectSystemObject), &address, Self.audioListener, clientData)
            }
            var cameraList = Self.cameraAddress(CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices))
            CMIOObjectRemovePropertyListener(CMIOObjectID(kCMIOObjectSystemObject), &cameraList, Self.cameraListener, clientData)
        }
    }

    private func isActive(_ state: Tracked) -> Bool {
        state.processes.contains { Self.audioFlag(kAudioProcessPropertyIsRunningInput, of: $0) }
            || state.cameras.contains { Self.cameraIsRunning($0) }
    }

    private static let systemSelectors = [kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyDevices]

    private func track(_ state: inout Tracked) {
        state.processes = Self.audioObjects(kAudioHardwarePropertyProcessObjectList)
        var running = Self.audioAddress(kAudioProcessPropertyIsRunningInput)
        for process in state.processes {
            AudioObjectAddPropertyListener(process, &running, Self.audioListener, clientData)
        }
        state.audioDevices = Self.audioObjects(kAudioHardwarePropertyDevices)
        var deviceRunning = Self.audioAddress(kAudioDevicePropertyDeviceIsRunningSomewhere)
        for device in state.audioDevices {
            AudioObjectAddPropertyListener(device, &deviceRunning, Self.audioListener, clientData)
        }
        state.cameras = Self.cameraDevices()
        var cameraRunning = Self.cameraAddress(CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere))
        for camera in state.cameras {
            CMIOObjectAddPropertyListener(camera, &cameraRunning, Self.cameraListener, clientData)
        }
    }

    /// Removing a listener from an object that has gone away fails harmlessly.
    private func untrack(_ state: inout Tracked) {
        var running = Self.audioAddress(kAudioProcessPropertyIsRunningInput)
        for process in state.processes {
            AudioObjectRemovePropertyListener(process, &running, Self.audioListener, clientData)
        }
        var deviceRunning = Self.audioAddress(kAudioDevicePropertyDeviceIsRunningSomewhere)
        for device in state.audioDevices {
            AudioObjectRemovePropertyListener(device, &deviceRunning, Self.audioListener, clientData)
        }
        var cameraRunning = Self.cameraAddress(CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere))
        for camera in state.cameras {
            CMIOObjectRemovePropertyListener(camera, &cameraRunning, Self.cameraListener, clientData)
        }
        state.processes = []
        state.audioDevices = []
        state.cameras = []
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
