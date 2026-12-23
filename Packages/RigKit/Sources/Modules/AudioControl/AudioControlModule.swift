import AppKit
import AudioToolbox
import Carbon
import CoreAudio
import CoreKit
import CoreUI
import Foundation
import Observation
import SwiftUI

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

public struct ActiveAudioApp: Identifiable, Equatable, Sendable {
    public let id: String
    public let pid: pid_t
    public let processObjectID: AudioObjectID
    public let name: String
    public let bundleID: String?
    public let isRunningOutput: Bool
    public var profile: AudioAppProfile

    public static func == (lhs: ActiveAudioApp, rhs: ActiveAudioApp) -> Bool {
        lhs.id == rhs.id
            && lhs.pid == rhs.pid
            && lhs.processObjectID == rhs.processObjectID
            && lhs.name == rhs.name
            && lhs.bundleID == rhs.bundleID
            && lhs.isRunningOutput == rhs.isRunningOutput
            && lhs.profile == rhs.profile
    }
}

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
    /// Per-app audio cannot hear apps: a tap failed with the permission status, or taps
    /// stayed silent while their apps played and no tap has ever heard anything (A3).
    public var audioCaptureBlocked = false
    /// A tap has heard sound since the module started, so capture is allowed.
    public var audioCaptureConfirmed = false
    /// Why an app's per-app settings are not applied right now, by app key.
    public var tapIssues: [String: String] = [:]
    public var bluetoothMicLockEnabled: Bool = false
    public var preferredInputDeviceUID: String = ""
    public var showMicMenuBarIcon: Bool = false
    public var perAppMixerEnabled: Bool = false

    public var defaultOutputDevice: AudioDeviceInfo? {
        outputDevices.first { $0.id == defaultOutputDeviceID }
    }

    public var nonBluetoothInputDevices: [AudioDeviceInfo] {
        inputDevices.filter { !$0.isBluetooth }
    }
}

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

/// Everything that belongs to one start of the module. A new start gets a new session, so
/// a late callback of an old generation finds `module.session !== session` and does
/// nothing, and the old generation's taps are torn down on its own work queue.
@MainActor
private final class AudioSession {
    struct VolumeRequest: Sendable {
        let device: AudioDeviceID
        let volume: Float
    }

    struct MuteRequest: Sendable {
        let device: AudioDeviceID
        let muted: Bool
    }

    let rt: ModuleRuntime
    let engine = AudioTapEngine()
    let listeners: AudioHardwareListeners
    let mic = MicMuteController()
    let outputVolume = LatestValue<VolumeRequest>()
    let outputMute = LatestValue<MuteRequest>()

    var tapHandles: [String: TapHandle] = [:]
    /// The profile each running tap's DSP was last given.
    var appliedProfiles: [String: AudioAppProfile] = [:]
    var backoff = TapBackoff()
    var captureHasWorked = false
    var reconcileRunning = false
    var reconcileAgain = false
    var hardwareRefreshScheduled = false
    var lockHUDPending = false
    var saveHandle: RuntimeHandle?
    var lastBluetoothToast: Date = .distantPast

    init(rt: ModuleRuntime) {
        self.rt = rt
        self.listeners = AudioHardwareListeners(moduleID: rt.id)
    }

    var isOpen: Bool { rt.isOpen }
}

@MainActor
public final class AudioControlModule: UtilityModule {
    public static let descriptor = ModuleDescriptor(
        id: RigModuleID.audioControl,
        name: "Audio",
        summary: "Set the volume of each app and mute the microphone",
        symbolName: "speaker.wave.2",
        optionalPermissions: [.audioCapture],
        supportsControlCenter: true
    )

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
            moduleName: AudioControlModule.descriptor.name,
            actionTitle: "Toggle microphone mute",
            usesCarbonEngine: true
        )
    ]

    public let state = AudioControlState()

    private var session: AudioSession?
    private var config = AudioControlConfig()
    /// The config as last loaded or saved, to tell our own saves coming back through
    /// `configDidChange` from changes made elsewhere (an import, a hand edit).
    private var storedConfig: AudioControlConfig?
    /// Settings changed while the module is not running are applied to the stored config.
    private var settingsStore: ModuleConfigStore?
    private var micStatusItem: NSStatusItem?
    private var micStatusTarget: AudioStatusBarTarget?
    private var appIconCache: [String: NSImage] = [:]

    public init() {}

    // MARK: Lifecycle

    public func start(_ rt: ModuleRuntime) async throws {
        let session = AudioSession(rt: rt)
        self.session = session
        // Capture evidence belongs to one run; it is gathered again.
        state.audioCaptureBlocked = false
        state.audioCaptureConfirmed = false
        state.tapIssues.removeAll()
        rt.onClose { [weak self, weak session] in
            // Process taps, HAL listeners and the status item have no runtime API.
            guard let self, let session else { return }
            self.close(session)
        }

        adopt(rt.config.load(AudioControlConfig.self))
        rt.hotkeys.bind("audioControl.toggleMicMute") { [weak self] in
            self?.toggleGlobalMicMute()
        }
        syncMicMenuBarItem()
        installHardwareListeners(session)
        requestHardwareRefresh(after: .zero)
        refreshActiveAudioApps()
        rt.every(.seconds(3), "refreshAudioApps") { [weak self] in
            self?.refreshActiveAudioApps()
        }
    }

    public func willStop(_ rt: ModuleRuntime) async {
        guard let session, session.rt === rt else { return }
        flushPendingSave(session)
        let engine = session.engine
        let listeners = session.listeners
        // Remove the taps (and so unmute their apps) before reporting stopped. If this
        // times out, close() queues the same teardown behind it.
        _ = try? await rt.blocking("stopTaps", timeout: .seconds(4)) {
            listeners.removeAll()
            engine.stopAll()
        }
        session.tapHandles.removeAll()
    }

    public func configDidChange(_ rt: ModuleRuntime) async {
        guard let session, session.rt === rt else { return }
        let stored = rt.config.load(AudioControlConfig.self)
        // Our own save coming back: nothing changed.
        guard stored != storedConfig else { return }
        session.saveHandle?.cancel()
        session.saveHandle = nil
        adopt(stored)
        syncMicMenuBarItem()
        enforceMicLock(showHUD: false)
        reconcileTaps()
    }

    private func close(_ session: AudioSession) {
        let engine = session.engine
        let listeners = session.listeners
        // The work queue is serial, so this runs after any tap pass still in flight.
        session.rt.workQueue.async {
            listeners.removeAll()
            engine.stopAll()
        }
        session.tapHandles.removeAll()
        session.appliedProfiles.removeAll()
        guard self.session === session else { return }
        self.session = nil
        removeMicMenuBarItem()
        state.tapIssues.removeAll()
    }

    // MARK: Config

    private func adopt(_ loaded: AudioControlConfig) {
        config = loaded
        storedConfig = loaded
        syncStateFromConfig()
    }

    private func syncStateFromConfig() {
        if state.bluetoothMicLockEnabled != config.bluetoothMicLockEnabled {
            state.bluetoothMicLockEnabled = config.bluetoothMicLockEnabled
        }
        if state.preferredInputDeviceUID != config.preferredInputDeviceUID {
            state.preferredInputDeviceUID = config.preferredInputDeviceUID
        }
        if state.showMicMenuBarIcon != config.showMicMenuBarIcon {
            state.showMicMenuBarIcon = config.showMicMenuBarIcon
        }
        if state.perAppMixerEnabled != config.perAppMixerEnabled {
            state.perAppMixerEnabled = config.perAppMixerEnabled
        }
        for index in state.activeApps.indices {
            let profile = config.profile(for: state.activeApps[index].id)
            if state.activeApps[index].profile != profile {
                state.activeApps[index].profile = profile
            }
        }
    }

    /// Applies a settings change. While running it is saved through the runtime, debounced
    /// for sliders so a drag does not write the config on every tick (A8). While stopped it
    /// is applied on top of what is stored, so stale in-memory values are never written.
    private func updateConfig(debounced: Bool = false, _ change: (inout AudioControlConfig) -> Void) {
        guard let session, session.isOpen else {
            guard let settingsStore else { return }
            var stored = settingsStore.load(AudioControlConfig.self)
            change(&stored)
            let clean = stored.sanitized()
            settingsStore.save(clean)
            adopt(clean)
            return
        }
        change(&config)
        syncStateFromConfig()
        session.saveHandle?.cancel()
        session.saveHandle = nil
        guard debounced else {
            saveConfig(session)
            return
        }
        session.saveHandle = session.rt.after(.milliseconds(400), "saveConfig") { [weak self, weak session] in
            guard let self, let session, self.session === session else { return }
            session.saveHandle = nil
            self.saveConfig(session)
        }
    }

    private func saveConfig(_ session: AudioSession) {
        let clean = config.sanitized()
        config = clean
        storedConfig = clean
        session.rt.config.save(clean)
    }

    private func flushPendingSave(_ session: AudioSession) {
        guard let handle = session.saveHandle else { return }
        handle.cancel()
        session.saveHandle = nil
        saveConfig(session)
    }

    // MARK: Devices and levels

    private func installHardwareListeners(_ session: AudioSession) {
        let listeners = session.listeners
        let moduleID = session.rt.id
        let onChange: @Sendable (AudioObjectPropertySelector) -> Void = { [weak self, weak session] selector in
            Task { @MainActor in
                guard let self, let session, self.session === session, session.isOpen else { return }
                ActivityTracker.main.run(moduleID: moduleID, label: "halEvent") {
                    self.hardwarePropertyChanged(selector)
                }
            }
        }
        session.rt.task("installListeners") {
            let count = try? await session.rt.blocking("installListeners", timeout: .seconds(3)) {
                listeners.install(onChange)
            }
            if let count, count < AudioHardwareListeners.selectors.count {
                session.rt.log.error("installed \(count) of \(AudioHardwareListeners.selectors.count) audio hardware listeners")
            }
        }
    }

    private func hardwarePropertyChanged(_ selector: AudioObjectPropertySelector) {
        switch selector {
        case kAudioHardwarePropertyDefaultInputDevice:
            requestHardwareRefresh(lockHUD: true)
        case kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices:
            requestHardwareRefresh()
        case kAudioHardwarePropertyProcessObjectList:
            refreshActiveAudioApps()
        default:
            break
        }
    }

    /// Device notifications come in bursts (connecting a headset sends several), so one
    /// read follows each burst instead of one per notification (A1).
    private func requestHardwareRefresh(lockHUD: Bool = false, after delay: Duration = .milliseconds(150)) {
        guard let session, session.isOpen else { return }
        session.lockHUDPending = session.lockHUDPending || lockHUD
        guard !session.hardwareRefreshScheduled else { return }
        session.hardwareRefreshScheduled = true
        session.rt.after(delay, "hardwareRefresh") { [weak self, weak session] in
            guard let self, let session, self.session === session else { return }
            session.hardwareRefreshScheduled = false
            let showHUD = session.lockHUDPending
            session.lockHUDPending = false
            self.readHardware(session, lockHUD: showHUD)
        }
    }

    private func readHardware(_ session: AudioSession, lockHUD: Bool) {
        session.rt.task("readHardware") { [weak self] in
            guard let snapshot = try? await session.rt.blocking("readHardware", timeout: .seconds(3), coalesce: true, {
                CoreAudioHAL.readSnapshot()
            }) else { return }
            guard let self, self.session === session, session.isOpen else { return }
            self.apply(snapshot)
            self.enforceMicLock(showHUD: lockHUD)
            self.reconcileTaps()
        }
    }

    private func apply(_ snapshot: AudioHardwareSnapshot) {
        let outputs = snapshot.devices.filter(\.hasOutput)
        let inputs = snapshot.devices.filter(\.hasInput)
        if state.outputDevices != outputs { state.outputDevices = outputs }
        if state.inputDevices != inputs { state.inputDevices = inputs }
        if state.defaultOutputDeviceID != snapshot.defaultOutputID { state.defaultOutputDeviceID = snapshot.defaultOutputID }
        if state.defaultInputDeviceID != snapshot.defaultInputID { state.defaultInputDeviceID = snapshot.defaultInputID }
        if let volume = snapshot.outputVolume {
            state.masterVolume = Double(volume).clamped(to: 0...1, nanDefault: state.masterVolume)
        }
        if let muted = snapshot.outputMuted {
            state.masterMuted = muted
        }
        if let micMuted = snapshot.isMicMuted {
            state.isMicMuted = micMuted
        }
        updateMicMenuBarIcon()
    }

    /// For the settings view: reads devices, levels and apps again.
    public func refreshDevicesAndLevels() {
        requestHardwareRefresh(after: .zero)
    }

    /// While stopped, shows what is stored; while running, refreshes from the hardware.
    func settingsDidAppear() {
        guard session != nil else {
            if let settingsStore {
                let stored = settingsStore.load(AudioControlConfig.self)
                if stored != storedConfig { adopt(stored) }
            }
            return
        }
        refreshDevicesAndLevels()
        refreshActiveAudioApps()
    }

    public func setMasterVolume(_ value: Double) {
        let clamped = value.clamped(to: 0...1, nanDefault: state.masterVolume)
        state.masterVolume = clamped
        if let session, session.isOpen, state.defaultOutputDeviceID != 0 {
            let box = session.outputVolume
            box.set(.init(device: state.defaultOutputDeviceID, volume: Float(clamped)))
            runHALWrite(session, "setOutputVolume") {
                guard let request = box.take() else { return }
                _ = CoreAudioHAL.setVolume(deviceID: request.device, scope: kAudioDevicePropertyScopeOutput, value: request.volume)
            }
        }
        if clamped > 0.01 && state.masterMuted {
            setMasterMuted(false)
        }
    }

    public func setMasterMuted(_ muted: Bool) {
        state.masterMuted = muted
        guard let session, session.isOpen, state.defaultOutputDeviceID != 0 else { return }
        let box = session.outputMute
        box.set(.init(device: state.defaultOutputDeviceID, muted: muted))
        runHALWrite(session, "setOutputMute") {
            guard let request = box.take() else { return }
            _ = CoreAudioHAL.setMute(deviceID: request.device, scope: kAudioDevicePropertyScopeOutput, muted: request.muted)
        }
    }

    /// A HAL write on the work queue. While one write per label waits, later ones join it,
    /// and it applies the newest value from its `LatestValue` box, so a volume drag never
    /// queues one round trip per tick.
    private func runHALWrite(_ session: AudioSession, _ label: StaticString, _ body: @escaping @Sendable () -> Void) {
        session.rt.task(label) {
            _ = try? await session.rt.blocking(label, coalesce: true, body)
        }
    }

    // MARK: Microphone

    public func toggleGlobalMicMute() {
        setGlobalMicMuted(!state.isMicMuted, showHUD: true)
    }

    public func setGlobalMicMuted(_ muted: Bool, showHUD: Bool) {
        guard let session, session.isOpen else { return }
        let previous = state.isMicMuted
        state.isMicMuted = muted
        updateMicMenuBarIcon()
        let mic = session.mic
        session.rt.task("micMute") { [weak self] in
            let outcome: MicMuteController.Outcome?
            do {
                outcome = try await session.rt.blocking("micMute") { mic.setMuted(muted) }
            } catch {
                // Timed out or closed; the next device read shows the real state.
                return
            }
            guard let self, self.session === session, session.isOpen else { return }
            switch outcome {
            case .some(let result):
                if showHUD {
                    HUDController.shared.show(
                        symbol: muted ? "mic.slash.fill" : "mic.fill",
                        title: muted ? "Microphone Muted" : "Microphone Live",
                        subtitle: .verbatim(result.inputName)
                    )
                }
            case .none:
                self.state.isMicMuted = previous
                self.updateMicMenuBarIcon()
                if showHUD {
                    NoticeController.shared.show(symbol: "mic.slash", title: "No Microphone", detail: "No active input device")
                }
            }
        }
    }

    public func setBluetoothMicLockEnabled(_ enabled: Bool) {
        let fallback = state.nonBluetoothInputDevices.first?.uid
        updateConfig { config in
            config.bluetoothMicLockEnabled = enabled
            if enabled, config.preferredInputDeviceUID.isEmpty, let fallback {
                config.preferredInputDeviceUID = fallback
            }
        }
        enforceMicLock(showHUD: false)
    }

    public func setPreferredInputDeviceUID(_ uid: String) {
        updateConfig { $0.preferredInputDeviceUID = uid }
        enforceMicLock(showHUD: false)
    }

    private func enforceMicLock(showHUD: Bool) {
        guard let session, session.isOpen,
              config.bluetoothMicLockEnabled,
              !config.preferredInputDeviceUID.isEmpty,
              let preferred = state.inputDevices.first(where: { $0.uid == config.preferredInputDeviceUID }) else {
            return
        }
        let preferredID = preferred.id
        let preferredName = preferred.name
        session.rt.task("micLock") { [weak self] in
            let switched = try? await session.rt.blocking("micLock") {
                CoreAudioHAL.enforceMicLock(preferredID: preferredID)
            }
            guard let self, self.session === session, session.isOpen, let blockedName = switched else { return }
            self.state.defaultInputDeviceID = preferredID
            if self.state.isMicMuted {
                self.setGlobalMicMuted(true, showHUD: false)
            }
            if showHUD && Date().timeIntervalSince(session.lastBluetoothToast) > 1.5 {
                session.lastBluetoothToast = Date()
                HUDController.shared.show(
                    symbol: "mic.badge.plus",
                    title: "Bluetooth Mic Locked",
                    subtitle: "Kept \(preferredName) (blocked \(blockedName))",
                    duration: 1.6
                )
            }
        }
    }

    public func setShowMicMenuBarIcon(_ show: Bool) {
        updateConfig { $0.showMicMenuBarIcon = show }
        syncMicMenuBarItem()
    }

    private func syncMicMenuBarItem() {
        if state.showMicMenuBarIcon, session != nil {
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
        let desc = state.isMicMuted ? String(localized: "Unmute microphone") : String(localized: "Mute microphone")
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

    // MARK: Per-app audio

    public func setPerAppMixerEnabled(_ enabled: Bool) {
        updateConfig { $0.perAppMixerEnabled = enabled }
        if !enabled {
            state.audioCaptureBlocked = false
        }
        state.tapIssues.removeAll()
        if let session {
            session.backoff.reset()
            updatePerAppHealth(session)
        }
        reconcileTaps()
    }

    public func refreshActiveAudioApps() {
        guard let session, session.isOpen else { return }
        session.rt.task("listAudioProcesses") { [weak self] in
            guard let processes = try? await session.rt.blocking("listAudioProcesses", timeout: .seconds(3), coalesce: true, {
                CoreAudioHAL.listAudioProcesses()
            }) else { return }
            guard let self, self.session === session, session.isOpen else { return }
            self.applyProcesses(processes, session: session)
        }
    }

    private func applyProcesses(_ processes: [AudioProcessSnapshot], session: AudioSession) {
        // pid -1 can appear more than once; RunningApps skips it (A0).
        let runningApps = RunningApps.byPID()
        let candidates = AudioAppResolver.resolve(
            processes,
            bundleIDForPID: { runningApps[$0]?.bundleIdentifier },
            tappedProcessIDs: Set(session.tapHandles.values.map(\.identity.processObjectID))
        )

        var list: [ActiveAudioApp] = []
        var icons: [String: NSImage] = [:]
        for candidate in candidates {
            let process = candidate.process
            let runningApp = runningApps[process.pid]
            let displayName = runningApp?.localizedName
                ?? candidate.bundleID?.split(separator: ".").last.map(String.init)
                ?? String(localized: "Process \(String(process.pid))")
            if let icon = runningApp?.icon ?? appIconCache[candidate.key] {
                icons[candidate.key] = icon
            }
            list.append(ActiveAudioApp(
                id: candidate.key,
                pid: process.pid,
                processObjectID: process.objectID,
                name: displayName,
                bundleID: candidate.bundleID,
                isRunningOutput: process.isRunningOutput,
                profile: config.profile(for: candidate.key)
            ))
        }
        list.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        appIconCache = icons
        if state.activeApps != list {
            state.activeApps = list
        }

        let keys = Set(list.map(\.id))
        session.backoff.prune(keeping: keys)
        let issues = state.tapIssues.filter { keys.contains($0.key) }
        if issues != state.tapIssues {
            state.tapIssues = issues
        }
        reconcileTaps()
    }

    public func icon(for appKey: String) -> NSImage? {
        appIconCache[appKey]
    }

    public func updateAppProfile(appID: String, mutate: (inout AudioAppProfile) -> Void) {
        let mixerWasEnabled = state.perAppMixerEnabled
        updateConfig(debounced: true) { config in
            var profile = config.profile(for: appID)
            mutate(&profile)
            config.setProfile(profile, for: appID)
            if !profile.sanitized().isDefault && !config.perAppMixerEnabled {
                config.perAppMixerEnabled = true
            }
        }
        let profile = config.profile(for: appID)
        if let index = state.activeApps.firstIndex(where: { $0.id == appID }), state.activeApps[index].profile != profile {
            state.activeApps[index].profile = profile
        }

        guard let session, session.isOpen else { return }
        if !mixerWasEnabled && state.perAppMixerEnabled {
            session.backoff.reset()
        }
        if let handle = session.tapHandles[appID],
           !profile.isDefault,
           let app = state.activeApps.first(where: { $0.id == appID }),
           handle.identity == TapIdentity(processObjectID: app.processObjectID, outputUID: outputUID(for: profile) ?? "") {
            // Lock-free: the IO thread picks it up on its next cycle.
            handle.dsp.update(profile: profile)
            session.appliedProfiles[appID] = profile
        } else {
            reconcileTaps()
        }
    }

    public func resetAppEQ(appID: String) {
        updateAppProfile(appID: appID) { profile in
            profile.bassDB = 0
            profile.midDB = 0
            profile.trebleDB = 0
        }
    }

    private func outputUID(for profile: AudioAppProfile) -> String? {
        TapPlanner.outputUID(
            for: profile,
            outputUIDs: Set(state.outputDevices.map(\.uid)),
            defaultOutputUID: state.defaultOutputDevice?.uid
        )
    }

    /// Brings the taps in line with the listed apps and their profiles. Creating and
    /// tearing down taps runs on the work queue (A1); one pass runs at a time and a request
    /// made during a pass runs one more pass after it.
    private func reconcileTaps() {
        guard let session, session.isOpen else { return }
        if session.reconcileRunning {
            session.reconcileAgain = true
            return
        }
        session.reconcileRunning = true
        session.rt.task("reconcileTaps") { [weak self] in
            defer { session.reconcileRunning = false }
            while let self, self.session === session, session.isOpen {
                session.reconcileAgain = false
                let desired = TapPlanner.desired(
                    enabled: self.state.perAppMixerEnabled,
                    apps: self.state.activeApps,
                    outputUIDs: Set(self.state.outputDevices.map(\.uid)),
                    defaultOutputUID: self.state.defaultOutputDevice?.uid,
                    backoff: session.backoff,
                    now: ProcessInfo.processInfo.systemUptime
                )
                let engine = session.engine
                let result = try? await session.rt.blocking("taps", timeout: .seconds(6)) {
                    engine.reconcile(desired)
                }
                guard self.session === session, session.isOpen else { return }
                if let result {
                    self.apply(result, desired: desired, session: session)
                }
                guard session.reconcileAgain else { return }
            }
        }
    }

    private func apply(_ result: TapReconcileResult, desired: [String: TapRequest], session: AudioSession) {
        session.tapHandles = result.active
        pushProfiles(result, desired: desired, session: session)
        let now = ProcessInfo.processInfo.systemUptime
        for key in result.failures.keys.sorted() {
            guard let kind = result.failures[key], let request = desired[key] else { continue }
            let delay = session.backoff.recordFailure(key, identity: request.identity, now: now)
            recordTapFailure(kind, key: key, retryIn: delay, session: session)
        }
        for key in result.started {
            guard let handle = result.active[key] else { continue }
            state.tapIssues[key] = nil
            scheduleTapCheck(key, sessionID: handle.sessionID, attempt: 1, session: session)
        }
        updatePerAppHealth(session)
    }

    /// New taps start with the profile of the plan, which a slider may have moved past
    /// while the pass ran; give every running tap the newest profile it does not have yet.
    private func pushProfiles(_ result: TapReconcileResult, desired: [String: TapRequest], session: AudioSession) {
        for key in result.started {
            session.appliedProfiles[key] = desired[key]?.profile
        }
        session.appliedProfiles = session.appliedProfiles.filter { result.active[$0.key] != nil }
        let profiles = Dictionary(firstWins: state.activeApps.map { ($0.id, $0.profile) })
        for (key, handle) in result.active {
            guard let profile = profiles[key], session.appliedProfiles[key] != profile else { continue }
            handle.dsp.update(profile: profile)
            session.appliedProfiles[key] = profile
        }
    }

    private func recordTapFailure(_ kind: TapFailureKind, key: String, retryIn delay: TimeInterval, session: AudioSession) {
        state.tapIssues[key] = kind.message
        let seconds = Int(clamping: delay, in: 0...3600, nanDefault: 0)
        session.rt.log.error("per-app audio for \(key, privacy: .private): \(kind.message, privacy: .public) Next try in \(seconds) s.")
        switch kind {
        case .permissionDenied, .silent:
            state.audioCaptureBlocked = true
            session.rt.observedPermission(.audioCapture, granted: false)
        case .processGone, .deviceUnavailable, .notRunning, .other:
            break
        }
    }

    private func scheduleTapCheck(_ key: String, sessionID: UInt64, attempt: Int, session: AudioSession) {
        let delay = attempt <= 1 ? TapCheck.firstDelay : TapCheck.secondDelay
        session.rt.after(delay, "tapCheck") { [weak self, weak session] in
            guard let self, let session, self.session === session else { return }
            self.checkTap(key, sessionID: sessionID, attempt: attempt, session: session)
        }
    }

    private func checkTap(_ key: String, sessionID: UInt64, attempt: Int, session: AudioSession) {
        guard let handle = session.tapHandles[key], handle.sessionID == sessionID else { return }
        let telemetry = handle.dsp.telemetry()
        let app = state.activeApps.first { $0.id == key }
        let verdict = TapCheck.evaluate(
            callbacks: telemetry.callbacks,
            nonSilentCallbacks: telemetry.nonSilent,
            appIsPlaying: app?.isRunningOutput ?? false,
            appIsMuted: app?.profile.isMuted ?? true,
            captureHasWorked: session.captureHasWorked,
            isLastCheck: attempt >= 2
        )
        switch verdict {
        case .working:
            session.captureHasWorked = true
            session.backoff.recordHealthy(key)
            state.tapIssues[key] = nil
            state.audioCaptureBlocked = false
            state.audioCaptureConfirmed = true
            session.rt.observedPermission(.audioCapture, granted: true)
            updatePerAppHealth(session)
        case .idle:
            session.backoff.recordHealthy(key)
            updatePerAppHealth(session)
        case .checkAgain:
            scheduleTapCheck(key, sessionID: sessionID, attempt: attempt + 1, session: session)
        case .failed(let kind):
            let delay = session.backoff.recordFailure(key, identity: handle.identity, now: ProcessInfo.processInfo.systemUptime)
            recordTapFailure(kind, key: key, retryIn: delay, session: session)
            updatePerAppHealth(session)
            // The backoff now leaves this app out, so the next pass removes the tap and the
            // app is no longer muted by it.
            reconcileTaps()
        }
    }

    private func updatePerAppHealth(_ session: AudioSession) {
        if state.perAppMixerEnabled && state.audioCaptureBlocked {
            session.rt.degrade("Per-app audio can't hear apps", key: "perAppAudio")
        } else if state.perAppMixerEnabled && session.backoff.maxFailures >= 3 {
            session.rt.degrade("Per-app audio keeps failing for an app", key: "perAppAudio")
        } else {
            session.rt.recover(key: "perAppAudio")
        }
    }

    // MARK: Views

    public func makeSettingsView(_ context: ModuleSettingsContext) -> AnyView {
        rememberSettingsStore(context)
        return AnyView(AudioControlSettingsView(module: self, state: state, context: context))
    }

    public func makeControls(_ context: ModuleSettingsContext) -> [ControlCenterItem] {
        rememberSettingsStore(context)
        return [
            ControlCenterItem(id: "audio.microphone") {
                AudioMicrophoneTile(module: self, state: state)
            },
            ControlCenterItem(id: "audio.sound", width: .full) {
                AudioSoundCard(module: self, state: state)
            }
        ]
    }

    private func rememberSettingsStore(_ context: ModuleSettingsContext) {
        if settingsStore == nil {
            settingsStore = ModuleConfigStore(moduleID: id, store: context.configStore)
        }
    }
}

private struct AudioMicrophoneTile: View {
    let module: AudioControlModule
    let state: AudioControlState

    var body: some View {
        ControlTile(
            "Microphone",
            status: state.isMicMuted ? "Muted" : "On",
            symbolName: state.isMicMuted ? "mic.slash.fill" : "mic.fill",
            isOn: !state.isMicMuted
        ) {
            module.toggleGlobalMicMute()
        }
    }
}

private struct AudioSoundCard: View {
    let module: AudioControlModule
    let state: AudioControlState

    @State private var showsApps = false

    private var apps: [ActiveAudioApp] {
        state.perAppMixerEnabled ? Array(state.activeApps.prefix(4)) : []
    }

    var body: some View {
        ControlCard("Sound") {
            if !apps.isEmpty {
                Button {
                    showsApps.toggle()
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(showsApps ? 90 : 0))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showsApps ? "Hide app volumes" : "Show app volumes")
            }
        } content: {
            ControlSlider(
                "Volume",
                symbolName: state.masterMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                value: Binding(
                    get: { state.masterVolume },
                    set: { module.setMasterVolume($0) }
                )
            )

            if showsApps {
                ForEach(apps) { app in
                    ControlAppSlider(
                        app.name,
                        icon: module.icon(for: app.id) ?? NSWorkspace.shared.icon(for: .application),
                        value: Binding(
                            get: { app.profile.volume / 2 },
                            set: { value in
                                module.updateAppProfile(appID: app.id) {
                                    $0.volume = value * 2
                                    if value > 0.005 { $0.isMuted = false }
                                }
                            }
                        )
                    )
                }
            }
        }
    }
}

private struct AudioControlSettingsView: View {
    let module: AudioControlModule
    let state: AudioControlState
    let context: ModuleSettingsContext

    var body: some View {
        Section {
            SettingsToggle("Show microphone in menu bar", isOn: Binding(
                get: { state.showMicMenuBarIcon },
                set: { module.setShowMicMenuBarIcon($0) }
            ))
        }

        Section {
            SettingsToggle("Keep built-in mic when headphones connect", isOn: Binding(
                get: { state.bluetoothMicLockEnabled },
                set: { module.setBluetoothMicLockEnabled($0) }
            ))

            Picker("Microphone", selection: Binding(
                get: { state.preferredInputDeviceUID },
                set: { module.setPreferredInputDeviceUID($0) }
            )) {
                Text("None").tag("")
                ForEach(state.nonBluetoothInputDevices) { device in
                    Text(device.name).tag(device.uid)
                }
            }
            .disabled(!state.bluetoothMicLockEnabled)
        } header: {
            Text("Mic lock")
        } footer: {
            Text("Keeps headphone audio at full quality.")
        }

        Section("Per-app audio") {
            SettingsToggle("Per-app volume", isOn: Binding(
                get: { state.perAppMixerEnabled },
                set: { module.setPerAppMixerEnabled($0) }
            ))

            if state.perAppMixerEnabled {
                if state.audioCaptureBlocked {
                    SettingsNotice("Per-app audio can't hear your apps", actionTitle: "Open System Settings…") {
                        context.permissionCenter.request(.audioCapture)
                    }
                } else if !state.audioCaptureConfirmed && !context.permissionCenter.audioCaptureGranted {
                    PermissionNotice(.audioCapture, center: context.permissionCenter)
                }

                ForEach(state.activeApps) { app in
                    AudioAppOptionsRow(
                        module: module,
                        app: app,
                        outputDevices: state.outputDevices,
                        issue: state.tapIssues[app.id]
                    )
                }
            }
        }
        .onAppear {
            module.settingsDidAppear()
        }
    }
}

private struct AudioAppOptionsRow: View {
    let module: AudioControlModule
    let app: ActiveAudioApp
    let outputDevices: [AudioDeviceInfo]
    let issue: String?

    @State private var showsOptions = false

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                if let bundleID = app.bundleID {
                    AppLabel(AppReference(bundleID: bundleID, name: app.name))
                } else {
                    Text(app.name)
                }
                if let issue {
                    Text(issue)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("Options…") {
                showsOptions = true
            }
            .popover(isPresented: $showsOptions, arrowEdge: .trailing) {
                options
            }
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Output", selection: Binding(
                get: { app.profile.outputDeviceUID ?? "" },
                set: { uid in
                    module.updateAppProfile(appID: app.id) { $0.outputDeviceUID = uid.isEmpty ? nil : uid }
                }
            )) {
                Text("System Default").tag("")
                ForEach(outputDevices) { device in
                    Text(device.name).tag(device.uid)
                }
            }

            equalizerSlider("Bass", value: app.profile.bassDB) { $0.bassDB = $1 }
            equalizerSlider("Mid", value: app.profile.midDB) { $0.midDB = $1 }
            equalizerSlider("Treble", value: app.profile.trebleDB) { $0.trebleDB = $1 }

            HStack {
                Spacer()
                Button("Reset") {
                    module.resetAppEQ(appID: app.id)
                }
            }
        }
        .padding(16)
        .frame(width: 300)
    }

    private func equalizerSlider(_ title: LocalizedStringResource, value: Double, apply: @escaping (inout AudioAppProfile, Double) -> Void) -> some View {
        LabeledContent {
            Slider(
                value: Binding(
                    get: { value },
                    set: { newValue in
                        module.updateAppProfile(appID: app.id) { apply(&$0, newValue) }
                    }
                ),
                in: -12...12,
                step: 0.5
            )
            .frame(width: 180)
            .accessibilityLabel(Text(title))
        } label: {
            Text(title)
        }
    }
}
