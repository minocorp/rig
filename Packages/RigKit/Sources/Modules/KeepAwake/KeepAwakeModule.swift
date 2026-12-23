import AppKit
import Carbon
import CoreKit
import CoreUI
import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import Observation
import SwiftUI

public struct WatchedAppItem: Codable, Identifiable, Hashable, Sendable {
    public var id: String { bundleID }
    public let bundleID: String
    public var name: String

    public init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }
}

public enum KeepAwakeReason: Equatable, Sendable {
    case manual
    case watchedApp(String)
    case acPower
}


struct KeepAwakeConfig: ModuleConfig {
    var defaultDurationMinutes: Int = 120
    var preventDisplaySleep: Bool = true
    var watchedApps: [WatchedAppItem] = []
    var stopOnLowBattery: Bool = true
    var lowBatteryPercent: Int = 20
    var autoActivateOnAC: Bool = false
    var clamshellEnabled: Bool = false
    var showMenuBarIcon: Bool = false
    /// The one-time offer to undo a `disablesleep` left by an earlier version was answered (§13).
    var sleepRestoreOfferAnswered: Bool = false

    /// 0 means indefinitely; a day is far more than the longest preset.
    static let durationRange = 0...(24 * 60)
    static let lowBatteryRange = 5...50

    func sanitized() -> KeepAwakeConfig {
        var copy = self
        copy.defaultDurationMinutes = defaultDurationMinutes.clamped(to: Self.durationRange)
        copy.lowBatteryPercent = lowBatteryPercent.clamped(to: Self.lowBatteryRange)
        return copy
    }
}

public struct PowerSourceSnapshot: Equatable, Sendable {
    public var hasBattery: Bool = false
    public var batteryPercent: Int = 100
    public var isPluggedIn: Bool = true
    public var isCharging: Bool = false

    public static func current() -> PowerSourceSnapshot {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef],
              !list.isEmpty else {
            return PowerSourceSnapshot(hasBattery: false, batteryPercent: 100, isPluggedIn: true, isCharging: false)
        }

        for source in list {
            guard let desc = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            let currentCap = desc[kIOPSCurrentCapacityKey as String] as? Int ?? 0
            let maxCap = max(1, desc[kIOPSMaxCapacityKey as String] as? Int ?? 100)
            let pct = max(0, min(100, Int(round(Double(currentCap) / Double(maxCap) * 100.0))))
            let stateStr = desc[kIOPSPowerSourceStateKey as String] as? String
            let pluggedIn = (stateStr == (kIOPSACPowerValue as String))
            let charging = (desc[kIOPSIsChargingKey as String] as? Bool) ?? false
            return PowerSourceSnapshot(
                hasBattery: true,
                batteryPercent: pct,
                isPluggedIn: pluggedIn,
                isCharging: charging
            )
        }

        return PowerSourceSnapshot(hasBattery: false, batteryPercent: 100, isPluggedIn: true, isCharging: false)
    }
}

@MainActor
@Observable
public final class KeepAwakeState {
    /// True only while the power assertion exists (C7).
    public var isActive: Bool = false
    public var reason: KeepAwakeReason?
    public var selectedMinutes: Int = 120
    public var endDate: Date?
    public var remainingSeconds: Int?
    public var power: PowerSourceSnapshot = PowerSourceSnapshot()

    public var preventDisplaySleep: Bool = true
    public var watchedApps: [WatchedAppItem] = []
    public var snoozedBundleIDs: Set<String> = []
    public var stopOnLowBattery: Bool = true
    public var lowBatteryPercent: Int = 20
    public var autoActivateOnAC: Bool = false
    public var clamshellEnabled: Bool = false
    public var clamshellApplied: Bool = false
    public var showMenuBarIcon: Bool = false

    /// Sleep is disabled system-wide and Rig's helper did not do it (§13).
    public var staleSleepOffer: Bool = false
    public var isRestoringSleep: Bool = false
    public var restoreSleepError: String?

    public var tileStatus: LocalizedStringResource {
        guard isActive else { return "Off" }
        guard reason == .manual || reason == nil, let remainingSeconds else { return "On" }
        let h = remainingSeconds / 3600
        let m = (remainingSeconds % 3600) / 60
        if h > 0 { return "\(h)h \(m)m" }
        if m > 0 { return "\(m)m" }
        return "\(max(1, remainingSeconds))s"
    }

    public var compactMenuBarLabel: String? {
        guard isActive, let remainingSeconds else { return nil }
        let h = remainingSeconds / 3600
        let m = (remainingSeconds % 3600) / 60
        if h > 0 {
            return m > 0 ? String(localized: "\(h)h \(m)m") : String(localized: "\(h)h")
        }
        return String(localized: "\(max(1, m))m")
    }
}

@MainActor
private final class KeepAwakeStatusBarTarget: NSObject {
    let onClick: @MainActor () -> Void
    init(onClick: @escaping @MainActor () -> Void) {
        self.onClick = onClick
    }
    @objc func handleClick(_ sender: Any?) {
        onClick()
    }
}

private final class PowerCallbackBox: @unchecked Sendable {
    let onChange: @Sendable () -> Void
    init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
    }
}

private func rigPowerSourceCallback(_ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    let box = Unmanaged<PowerCallbackBox>.fromOpaque(context).takeUnretainedValue()
    box.onChange()
}

/// The IOPowerSources change notification, a run loop source on the main run loop. The
/// runtime has no API for it, so the module removes it through `rt.onClose`.
@MainActor
private final class PowerSourceObserver {
    private var source: CFRunLoopSource?
    private var unmanaged: Unmanaged<PowerCallbackBox>?

    init(onChange: @escaping @Sendable () -> Void) {
        let box = PowerCallbackBox(onChange: onChange)
        let unmanaged = Unmanaged.passRetained(box)
        if let source = IOPSNotificationCreateRunLoopSource(rigPowerSourceCallback, unmanaged.toOpaque())?.takeRetainedValue() {
            self.unmanaged = unmanaged
            self.source = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        } else {
            unmanaged.release()
        }
    }

    func invalidate() {
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
            self.source = nil
        }
        unmanaged?.release()
        unmanaged = nil
    }
}

@MainActor
public final class KeepAwakeModule: UtilityModule {
    public static let descriptor = ModuleDescriptor(
        id: RigModuleID.keepAwake,
        name: "Keep Awake",
        summary: "Stop the Mac from sleeping",
        symbolName: "cup.and.saucer",
        optionalPermissions: [.systemHelper],
        effects: [.clamshellSleep],
        supportsControlCenter: true
    )

    public let defaultHotkeys: [String: HotkeySpec] = [
        "keepAwake.toggle": HotkeySpec(
            keyCode: UInt32(kVK_ANSI_K),
            modifiers: ["control", "option", "shift"]
        )
    ]

    public let hotkeyDescriptors: [HotkeyDescriptor] = [
        HotkeyDescriptor(
            id: "keepAwake.toggle",
            moduleID: RigModuleID.keepAwake,
            moduleName: KeepAwakeModule.descriptor.name,
            actionTitle: "Toggle Keep Awake",
            usesCarbonEngine: true
        )
    ]

    public let state = KeepAwakeState()

    /// What the user or a trigger asked for. `state.isActive` follows once the power
    /// assertion exists.
    private struct Session: Equatable {
        var reason: KeepAwakeReason
        var endDate: Date?
    }

    private var runtime: ModuleRuntime?
    /// Settings can change the configuration while the module is off.
    private var settingsConfig: ModuleConfigStore?
    private var config = KeepAwakeConfig()
    private var session: Session?
    /// The last session ended because macOS refused the assertion.
    private var assertionRefused = false
    private let assertion = PowerAssertionBox()
    /// Assertion changes and helper calls run here one at a time (C7).
    private let lane = SerialLane()
    private var countdown: RuntimeHandle?

    private var manualACOverride = false
    private var wasPluggedInLastCheck = true

    private var statusItem: NSStatusItem?
    private var statusTarget: KeepAwakeStatusBarTarget?

    private static let assertionHealthKey = "assertion"
    private static let clamshellHealthKey = "clamshell"

    public init() {}

    public func start(_ rt: ModuleRuntime) async throws {
        runtime = rt
        session = nil
        state.isActive = false
        state.clamshellApplied = false
        loadConfig(rt.config)

        rt.hotkeys.bind("keepAwake.toggle") { [weak self] in
            self?.toggleManual(showHUD: true)
        }

        rt.observe(.workspace, NSWorkspace.didLaunchApplicationNotification, "apps.launch") { [weak self] note in
            guard let self else { return }
            if let bid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier {
                self.state.snoozedBundleIDs.remove(bid)
            }
            self.evaluateSmartTriggers()
        }
        rt.observe(.workspace, NSWorkspace.didTerminateApplicationNotification, "apps.terminate") { [weak self] note in
            guard let self else { return }
            if let bid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier {
                self.state.snoozedBundleIDs.remove(bid)
            }
            self.evaluateSmartTriggers()
        }
        rt.observe(.workspace, NSWorkspace.didWakeNotification, "wake") { [weak self] _ in
            self?.recomputeRemainingFromEndDate()
            self?.schedulePowerRefresh()
        }

        let powerObserver = PowerSourceObserver { [weak self] in
            Task { @MainActor [weak self] in
                self?.schedulePowerRefresh()
            }
        }
        rt.onClose { powerObserver.invalidate() }

        // Also retries a lid-closed hold or an assertion that failed (C7).
        rt.every(.seconds(30), "power.poll") { [weak self] in
            self?.schedulePowerRefresh()
            self?.schedulePowerSync()
        }

        // Fallbacks for a stop that ran out of time; willStop normally releases both.
        let assertion = assertion
        let workQueue = rt.workQueue
        let helper = rt.services.helper
        rt.onClose { [weak self] in
            if assertion.current != nil {
                workQueue.async { _ = assertion.apply(nil) }
            }
            if let self, self.state.clamshellApplied, let helper {
                self.state.clamshellApplied = false
                Task { @MainActor in _ = await helper.setClamshellSleepDisabled(false) }
            }
            self?.removeMenuBarItem()
        }

        syncMenuBarItem()

        // The triggers need the real power state first; reading it is IPC.
        rt.task("power.initial") { [weak self] in
            await self?.refreshPower()
            await self?.checkStaleSleepDisabled()
        }
    }

    public func willStop(_ rt: ModuleRuntime) async {
        session = nil
        countdown?.cancel()
        countdown = nil
        await syncPower()
        removeMenuBarItem()
        state.isActive = false
        state.reason = nil
        state.endDate = nil
        state.remainingSeconds = nil
        runtime = nil
    }

    public func configDidChange(_ rt: ModuleRuntime) async {
        loadConfig(rt.config)
        syncMenuBarItem()
        evaluateSmartTriggers()
        // Picks up a changed display mode and the lid-closed setting.
        await syncPower()
    }

    // MARK: Config

    private var configAccess: ModuleConfigStore? {
        runtime?.config ?? settingsConfig
    }

    private func loadConfig(_ access: ModuleConfigStore) {
        var loaded = access.load(KeepAwakeConfig.self)
        if loaded.watchedApps.isEmpty,
           let legacyBundleIDs = access.value("watchedBundleIDs")?.stringArrayValue,
           !legacyBundleIDs.isEmpty {
            loaded.watchedApps = legacyBundleIDs.map { bid in
                WatchedAppItem(bundleID: bid, name: Self.displayName(forBundleID: bid))
            }
        }
        config = loaded
        state.selectedMinutes = loaded.defaultDurationMinutes
        state.preventDisplaySleep = loaded.preventDisplaySleep
        state.watchedApps = loaded.watchedApps
        state.stopOnLowBattery = loaded.stopOnLowBattery
        state.lowBatteryPercent = loaded.lowBatteryPercent
        state.autoActivateOnAC = loaded.autoActivateOnAC
        state.clamshellEnabled = loaded.clamshellEnabled
        state.showMenuBarIcon = loaded.showMenuBarIcon
        if loaded.sleepRestoreOfferAnswered {
            state.staleSleepOffer = false
        }
    }

    private func persistConfig() {
        config.defaultDurationMinutes = state.selectedMinutes
        config.preventDisplaySleep = state.preventDisplaySleep
        config.watchedApps = state.watchedApps
        config.stopOnLowBattery = state.stopOnLowBattery
        config.lowBatteryPercent = state.lowBatteryPercent
        config.autoActivateOnAC = state.autoActivateOnAC
        config.clamshellEnabled = state.clamshellEnabled
        config.showMenuBarIcon = state.showMenuBarIcon
        config = config.sanitized()
        configAccess?.save(config)
    }

    // MARK: User actions

    public func toggleManual(showHUD: Bool = false) {
        if session != nil {
            deactivateByUser(showHUD: showHUD)
        } else {
            activate(minutes: state.selectedMinutes, showHUD: showHUD)
        }
    }

    public func activate(minutes: Int, showHUD: Bool = false) {
        guard runtime != nil else { return }
        let minutes = minutes.clamped(to: KeepAwakeConfig.durationRange)
        state.selectedMinutes = minutes
        state.snoozedBundleIDs.removeAll()
        manualACOverride = false

        let targetEndDate: Date? = minutes > 0 ? Date().addingTimeInterval(TimeInterval(minutes * 60)) : nil
        let subtitle: LocalizedStringResource
        if minutes == 0 {
            subtitle = "Indefinitely"
        } else if minutes >= 60 && minutes % 60 == 0 {
            subtitle = "\(minutes / 60)h"
        } else {
            subtitle = "\(minutes)m"
        }
        beginSession(Session(reason: .manual, endDate: targetEndDate), hudSubtitle: showHUD ? subtitle : nil)
    }

    public func deactivateByUser(showHUD: Bool = false) {
        let watchedIDs = Set(state.watchedApps.map(\.bundleID))
        if !watchedIDs.isEmpty {
            for bid in runningApps().keys where watchedIDs.contains(bid) {
                state.snoozedBundleIDs.insert(bid)
            }
        }
        if state.autoActivateOnAC && state.power.isPluggedIn {
            manualACOverride = true
        }

        endSession()
        if showHUD {
            HUDController.shared.show(symbol: "cup.and.saucer", title: "Keep Awake Off")
        }
    }

    public func setDefaultDuration(minutes: Int) {
        state.selectedMinutes = minutes.clamped(to: KeepAwakeConfig.durationRange)
        persistConfig()
    }

    public func setPreventDisplaySleep(_ prevent: Bool) {
        guard state.preventDisplaySleep != prevent else { return }
        state.preventDisplaySleep = prevent
        persistConfig()
        schedulePowerSync()
    }

    public func setStopOnLowBattery(_ enabled: Bool) {
        state.stopOnLowBattery = enabled
        persistConfig()
        evaluateSmartTriggers()
    }

    public func setLowBatteryPercent(_ percent: Int) {
        state.lowBatteryPercent = percent.clamped(to: KeepAwakeConfig.lowBatteryRange)
        persistConfig()
        evaluateSmartTriggers()
    }

    public func setAutoActivateOnAC(_ enabled: Bool) {
        state.autoActivateOnAC = enabled
        if !enabled {
            manualACOverride = false
            if session?.reason == .acPower {
                endSession()
            }
        }
        persistConfig()
        evaluateSmartTriggers()
    }

    public func setClamshellEnabled(_ enabled: Bool) {
        state.clamshellEnabled = enabled
        if enabled {
            state.staleSleepOffer = false
        }
        persistConfig()
        schedulePowerSync()
    }

    public func setShowMenuBarIcon(_ show: Bool) {
        state.showMenuBarIcon = show
        persistConfig()
        syncMenuBarItem()
    }

    public func addWatchedApp(bundleID: String, name: String) {
        guard !bundleID.isEmpty,
              !state.watchedApps.contains(where: { $0.bundleID == bundleID }) else {
            return
        }
        state.watchedApps.append(WatchedAppItem(bundleID: bundleID, name: name))
        state.watchedApps.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        state.snoozedBundleIDs.remove(bundleID)
        persistConfig()
        evaluateSmartTriggers()
    }

    public func removeWatchedApp(bundleID: String) {
        state.watchedApps.removeAll { $0.bundleID == bundleID }
        state.snoozedBundleIDs.remove(bundleID)
        persistConfig()
        evaluateSmartTriggers()
    }

    private static func displayName(forBundleID bundleID: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return url.deletingPathExtension().lastPathComponent
        }
        return bundleID.split(separator: ".").last.map(String.init) ?? bundleID
    }

    // MARK: Session

    private func beginSession(_ next: Session, hudSubtitle: LocalizedStringResource?) {
        session = next
        updateCountdown()
        guard let rt = runtime else { return }
        rt.task("session.begin") { [weak self] in
            guard let self else { return }
            await self.syncPower()
            guard let hudSubtitle else { return }
            if self.state.isActive, self.session == next {
                HUDController.shared.show(symbol: "cup.and.saucer.fill", title: "Keep Awake On", subtitle: hudSubtitle)
            } else if self.session == nil, self.assertionRefused {
                NoticeController.shared.show(title: "Keep Awake Failed", detail: "macOS refused the request")
            }
        }
    }

    private func endSession() {
        session = nil
        updateCountdown()
        publish()
        schedulePowerSync()
    }

    private func updateCountdown() {
        if session?.endDate != nil {
            guard countdown == nil, let rt = runtime else { return }
            countdown = rt.every(.seconds(1), "countdown") { [weak self] in
                self?.recomputeRemainingFromEndDate()
            }
        } else {
            countdown?.cancel()
            countdown = nil
        }
    }

    private func recomputeRemainingFromEndDate() {
        guard let session, let endDate = session.endDate else {
            updateCountdown()
            return
        }
        let rem = Int(clamping: endDate.timeIntervalSinceNow.rounded(.up), nanDefault: 0)
        if rem <= 0 {
            endSession()
            HUDController.shared.show(symbol: "cup.and.saucer", title: "Keep Awake Off")
            evaluateSmartTriggers()
        } else if state.isActive {
            state.remainingSeconds = rem
            updateMenuBarIcon()
        }
    }

    /// Shows the session only while the assertion exists (C7).
    private func publish() {
        let active = session != nil && assertion.current != nil
        state.isActive = active
        state.reason = active ? session?.reason : nil
        state.endDate = active ? session?.endDate : nil
        if active, let endDate = session?.endDate {
            state.remainingSeconds = max(0, Int(clamping: endDate.timeIntervalSinceNow.rounded(.up), nanDefault: 0))
        } else {
            state.remainingSeconds = nil
        }
        updateMenuBarIcon()
    }

    // MARK: Power changes (serialized)

    private func schedulePowerSync() {
        guard runtime != nil else { return }
        lane.enqueue("power") { [weak self] in
            await self?.applyPowerState()
        }
    }

    /// Brings the assertion and the lid-closed hold in line with the session and waits.
    private func syncPower() async {
        await lane.run("power") { [weak self] in
            await self?.applyPowerState()
        }
    }

    private func applyPowerState() async {
        await applyAssertion()
        publish()
        await applyClamshell()
    }

    private func applyAssertion() async {
        guard let rt = runtime, rt.isOpen else { return }
        let want: PowerAssertionKind? = session == nil ? nil : (state.preventDisplaySleep ? .preventDisplaySleep : .preventSystemSleep)
        guard want != assertion.current else {
            rt.recover(key: Self.assertionHealthKey)
            return
        }
        let box = assertion
        do {
            let outcome = try await rt.blocking("assertion", timeout: .seconds(2)) { box.apply(want) }
            if case .failed(let error) = outcome {
                rt.log.error("could not create the power assertion: \(error.description, privacy: .public)")
                rt.degrade("Could not keep the Mac awake (\(error.description))", key: Self.assertionHealthKey)
            } else {
                rt.recover(key: Self.assertionHealthKey)
            }
        } catch {
            rt.log.error("power assertion change failed: \(String(describing: error), privacy: .public)")
        }
        // A session macOS refused ends; triggers ask again on the next check.
        assertionRefused = session != nil && assertion.current == nil
        if assertionRefused {
            session = nil
            updateCountdown()
        }
    }

    /// Holds or releases `disablesleep` through RigSystemHelper. The helper ties the hold to
    /// this connection, so a crash releases it (§5.3).
    private func applyClamshell() async {
        guard let rt = runtime, rt.isOpen, let helper = rt.services.helper else { return }
        let want = state.isActive && state.clamshellEnabled
        guard want != state.clamshellApplied else {
            rt.recover(key: Self.clamshellHealthKey)
            return
        }
        let (ok, message) = await helper.setClamshellSleepDisabled(want)
        if ok {
            state.clamshellApplied = want
            rt.recover(key: Self.clamshellHealthKey)
        } else if helper.status != .enabled {
            // Without the helper nothing is held; Settings asks to install it.
            state.clamshellApplied = false
            rt.recover(key: Self.clamshellHealthKey)
        } else {
            rt.log.error("lid-closed hold \(want ? "on" : "off", privacy: .public) failed: \(message ?? "no reply", privacy: .public)")
            rt.degrade("Keep awake with the lid closed: \(message ?? "the helper did not reply")", key: Self.clamshellHealthKey)
        }
    }

    // MARK: Power source and triggers

    private func schedulePowerRefresh() {
        runtime?.task("power.refresh") { [weak self] in
            await self?.refreshPower()
        }
    }

    private func refreshPower() async {
        guard let rt = runtime else { return }
        let snapshot: PowerSourceSnapshot
        do {
            snapshot = try await rt.blocking("power.read", coalesce: true) { PowerSourceSnapshot.current() }
        } catch {
            return
        }
        let prevPlugged = wasPluggedInLastCheck
        state.power = snapshot
        wasPluggedInLastCheck = snapshot.isPluggedIn
        if prevPlugged && !snapshot.isPluggedIn {
            manualACOverride = false
        }
        evaluateSmartTriggers()
    }

    /// Running apps by bundle ID, with their names. pid <= 0 and duplicates are skipped (§6.3).
    private func runningApps() -> [String: String] {
        let byPID = RunningApps.map { app -> (String, String)? in
            guard let bid = app.bundleIdentifier else { return nil }
            return (bid, app.localizedName ?? "")
        }
        return Dictionary(firstWins: byPID.values.map { ($0.0, $0.1) })
    }

    private func evaluateSmartTriggers() {
        guard runtime != nil else { return }
        let input = SmartTriggerInput(
            power: state.power,
            stopOnLowBattery: state.stopOnLowBattery,
            lowBatteryPercent: state.lowBatteryPercent,
            autoActivateOnAC: state.autoActivateOnAC,
            manualACOverride: manualACOverride,
            reason: session?.reason,
            watchedApps: state.watchedApps,
            snoozedBundleIDs: state.snoozedBundleIDs,
            runningApps: state.watchedApps.isEmpty ? [:] : runningApps()
        )
        switch SmartTriggers.decide(input) {
        case .keep:
            break
        case .stopForLowBattery(let percent):
            endSession()
            // Stays on screen: this happens on its own, often while nobody is looking.
            NoticeController.shared.show(
                symbol: "battery.25percent",
                title: "Keep Awake Off",
                detail: "Battery at \(percent)%"
            )
        case .activate(let reason):
            beginSession(Session(reason: reason, endDate: nil), hudSubtitle: nil)
        case .deactivate:
            endSession()
        }
    }

    // MARK: Stale disablesleep (§13)

    /// Offers once, in Settings, to undo a system-wide `disablesleep` that Rig's helper did
    /// not set (an earlier Rig may have left it after a crash). Never reverts it alone.
    private func checkStaleSleepDisabled() async {
        guard let rt = runtime, let helper = rt.services.helper, !config.sleepRestoreOfferAnswered else { return }
        await lane.run { [weak self] in
            guard let self, rt.isOpen else { return }
            helper.refreshStatus()
            guard helper.status == .enabled else { return }
            let sleepDisabled = await helper.getClamshellSleepDisabled()
            guard sleepDisabled else {
                self.state.staleSleepOffer = false
                return
            }
            let path = StaleSleepOffer.helperMarkerPath
            let markerExists = (try? await rt.blocking("helper.marker") { FileManager.default.fileExists(atPath: path) }) ?? true
            self.state.staleSleepOffer = StaleSleepOffer.shouldOffer(
                alreadyAnswered: self.config.sleepRestoreOfferAnswered,
                helperEnabled: true,
                sleepDisabled: sleepDisabled,
                helperMarkerExists: markerExists,
                clamshellEnabled: self.state.clamshellEnabled,
                clamshellApplied: self.state.clamshellApplied
            )
            if self.state.staleSleepOffer {
                rt.log.info("sleep is disabled system-wide without a helper hold; offering to restore it")
            }
        }
    }

    /// The user chose to restore sleep. The helper only reverts a hold it made, so it takes
    /// the hold and drops it, which runs `pmset disablesleep 0` as root.
    public func restoreSystemSleep() {
        guard let rt = runtime, let helper = rt.services.helper, !state.isRestoringSleep else { return }
        state.isRestoringSleep = true
        state.restoreSleepError = nil
        rt.task("sleep.restore") { [weak self] in
            await self?.lane.run { [weak self] in
                guard let self, rt.isOpen else { return }
                guard !self.state.clamshellEnabled, !self.state.clamshellApplied else {
                    self.state.staleSleepOffer = false
                    return
                }
                let (held, holdMessage) = await helper.setClamshellSleepDisabled(true)
                let (released, releaseMessage) = await helper.setClamshellSleepDisabled(false)
                let stillDisabled = await helper.getClamshellSleepDisabled()
                if held, released, !stillDisabled {
                    rt.log.info("restored system sleep at the user's request")
                    self.answerStaleSleepOffer()
                    HUDController.shared.show(symbol: "moon.zzz", title: "Sleep Restored")
                } else {
                    let detail = holdMessage ?? releaseMessage ?? String(localized: "sleep is still disabled")
                    rt.log.error("could not restore system sleep: \(detail, privacy: .public)")
                    self.state.restoreSleepError = String(localized: "Could not restore sleep (\(detail)).")
                }
            }
            self?.state.isRestoringSleep = false
        }
    }

    public func dismissStaleSleepOffer() {
        answerStaleSleepOffer()
    }

    private func answerStaleSleepOffer() {
        state.staleSleepOffer = false
        state.restoreSleepError = nil
        config.sleepRestoreOfferAnswered = true
        persistConfig()
    }

    // MARK: Menu bar

    private func syncMenuBarItem() {
        if state.showMenuBarIcon && runtime != nil {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                let target = KeepAwakeStatusBarTarget { [weak self] in
                    self?.toggleManual(showHUD: true)
                }
                item.button?.target = target
                item.button?.action = #selector(KeepAwakeStatusBarTarget.handleClick(_:))
                statusTarget = target
                statusItem = item
            }
            updateMenuBarIcon()
        } else {
            removeMenuBarItem()
        }
    }

    private func updateMenuBarIcon() {
        guard let button = statusItem?.button else { return }
        let symbol = state.isActive ? "cup.and.saucer.fill" : "cup.and.saucer"
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: String(localized: "Keep Awake"))
        button.imagePosition = .imageLeading
        if let label = state.compactMenuBarLabel {
            button.title = " \(label)"
            button.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize(for: .small), weight: .medium)
        } else {
            button.title = ""
        }
        button.toolTip = String(localized: "Keep Awake")
    }

    private func removeMenuBarItem() {
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
            statusTarget = nil
        }
    }

    // MARK: Views

    public func makeSettingsView(_ context: ModuleSettingsContext) -> AnyView {
        let access = ModuleConfigStore(moduleID: id, store: context.configStore)
        settingsConfig = access
        if runtime == nil {
            loadConfig(access)
        }
        return AnyView(KeepAwakeSettingsView(module: self, state: state, context: context))
    }

    public func makeControls(_ context: ModuleSettingsContext) -> [ControlCenterItem] {
        [ControlCenterItem(id: "keepAwake.tile") { KeepAwakeTile(module: self, state: state) }]
    }
}

private struct KeepAwakeTile: View {
    let module: KeepAwakeModule
    let state: KeepAwakeState

    private let durations: [(title: LocalizedStringResource, minutes: Int)] = [
        ("15 Minutes", 15), ("30 Minutes", 30), ("1 Hour", 60), ("2 Hours", 120), ("Indefinitely", 0)
    ]

    var body: some View {
        ControlTile(
            "Keep Awake",
            status: state.tileStatus,
            symbolName: "cup.and.saucer",
            isOn: state.isActive,
            action: { module.toggleManual() },
            menu: {
                ForEach(durations, id: \.minutes) { duration in
                    Button(duration.title) {
                        module.activate(minutes: duration.minutes)
                    }
                }
            }
        )
    }
}


private struct KeepAwakeSettingsView: View {
    let module: KeepAwakeModule
    let state: KeepAwakeState
    let context: ModuleSettingsContext

    private var batteryStopBinding: Binding<Int> {
        Binding(
            get: { state.stopOnLowBattery ? state.lowBatteryPercent : 0 },
            set: { percent in
                if percent == 0 {
                    module.setStopOnLowBattery(false)
                } else {
                    module.setLowBatteryPercent(percent)
                    module.setStopOnLowBattery(true)
                }
            }
        )
    }

    var body: some View {
        if state.staleSleepOffer {
            Section {
                SettingsNotice(
                    "Sleep is turned off for this whole Mac, and Rig's helper did not do it. An earlier version of Rig may have left it after quitting unexpectedly. Restore normal sleep?",
                    actionTitle: state.isRestoringSleep ? nil : "Restore Sleep"
                ) {
                    module.restoreSystemSleep()
                }
                if let error = state.restoreSleepError {
                    SettingsNotice(.verbatim(error), severity: .error)
                }
                Button("Keep Sleep Off") {
                    module.dismissStaleSleepOffer()
                }
                .disabled(state.isRestoringSleep)
            }
        }

        Section {
            Picker("Default duration", selection: Binding(
                get: { state.selectedMinutes },
                set: { module.setDefaultDuration(minutes: $0) }
            )) {
                Text("15 Minutes").tag(15)
                Text("30 Minutes").tag(30)
                Text("1 Hour").tag(60)
                Text("2 Hours").tag(120)
                Text("4 Hours").tag(240)
                Text("Indefinitely").tag(0)
            }
            SettingsToggle("Keep display on", isOn: Binding(
                get: { state.preventDisplaySleep },
                set: { module.setPreventDisplaySleep($0) }
            ))
            SettingsToggle("Show in menu bar", isOn: Binding(
                get: { state.showMenuBarIcon },
                set: { module.setShowMenuBarIcon($0) }
            ))
        }

        Section("Start automatically") {
            SettingsToggle("When connected to power", isOn: Binding(
                get: { state.autoActivateOnAC },
                set: { module.setAutoActivateOnAC($0) }
            ))
        }

        Section("Stay awake while these apps are open") {
            AppListEditor(
                state.watchedApps.map { AppReference(bundleID: $0.bundleID, name: $0.name) },
                onAdd: { module.addWatchedApp(bundleID: $0.bundleID, name: $0.name) },
                onRemove: { module.removeWatchedApp(bundleID: $0.bundleID) }
            )
        }

        Section {
            DisclosureGroup("Advanced") {
                Picker("Stop on low battery", selection: batteryStopBinding) {
                    Text("Never").tag(0)
                    ForEach(Array(stride(from: 5, through: 50, by: 5)), id: \.self) { percent in
                        Text("At \(percent)%").tag(percent)
                    }
                }
                SettingsToggle("Stay awake with the lid closed", isOn: Binding(
                    get: { state.clamshellEnabled },
                    set: { module.setClamshellEnabled($0) }
                ))
                if state.clamshellEnabled && context.helperManager.status != .enabled {
                    SettingsNotice("Needs the Rig helper", actionTitle: "Install…") {
                        context.helperManager.installOrApprove()
                    }
                }
            }
        }
    }
}
