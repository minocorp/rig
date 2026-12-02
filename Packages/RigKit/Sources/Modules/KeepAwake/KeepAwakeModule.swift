import AppKit
import Carbon
import CoreKit
import CoreUI
import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import Observation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Models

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

private struct KeepAwakeConfig: Codable, Equatable, Sendable {
    var defaultDurationMinutes: Int = 120 // 0 = indefinite
    var preventDisplaySleep: Bool = true
    var watchedApps: [WatchedAppItem] = []
    var stopOnLowBattery: Bool = true
    var lowBatteryPercent: Int = 20
    var autoActivateOnAC: Bool = false
    var clamshellEnabled: Bool = false
    var showMenuBarIcon: Bool = false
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

// MARK: - Observable State

@MainActor
@Observable
public final class KeepAwakeState {
    public var isActive: Bool = false
    public var reason: KeepAwakeReason?
    public var selectedMinutes: Int = 120 // 0 = indefinite
    public var endDate: Date?
    public var remainingSeconds: Int?
    public var power: PowerSourceSnapshot = PowerSourceSnapshot.current()

    // Persisted preferences mirrored for reactive UI
    public var preventDisplaySleep: Bool = true
    public var watchedApps: [WatchedAppItem] = []
    public var snoozedBundleIDs: Set<String> = []
    public var stopOnLowBattery: Bool = true
    public var lowBatteryPercent: Int = 20
    public var autoActivateOnAC: Bool = false
    public var clamshellEnabled: Bool = false
    public var clamshellApplied: Bool = false
    public var clamshellStatusMessage: String?
    public var showMenuBarIcon: Bool = false

    public var statusLabel: String {
        guard isActive else {
            if !snoozedBundleIDs.isEmpty {
                return "Off (watched app snoozed)"
            }
            return "Off"
        }
        switch reason {
        case .watchedApp(let appName):
            return "Active while \(appName) is running"
        case .acPower:
            return "Active on AC power"
        case .manual, .none:
            guard let remainingSeconds else { return "Indefinite" }
            let h = remainingSeconds / 3600
            let m = (remainingSeconds % 3600) / 60
            let s = remainingSeconds % 60
            if h > 0 {
                return "\(h)h \(m)m remaining"
            }
            if m > 0 {
                return "\(m)m \(s)s remaining"
            }
            return "\(max(1, s))s remaining"
        }
    }

    public var compactMenuBarLabel: String? {
        guard isActive, let remainingSeconds else { return nil }
        let h = remainingSeconds / 3600
        let m = (remainingSeconds % 3600) / 60
        if h > 0 {
            return "\(h)h\(m > 0 ? "\(m)m" : "")"
        }
        return "\(max(1, m))m"
    }
}

// MARK: - Helper Boxes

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

// MARK: - KeepAwakeModule

@MainActor
public final class KeepAwakeModule: UtilityModule {
    public let id = RigModuleID.keepAwake
    public let name = "Keep Awake"
    public let summary = "Prevent sleep with timers, clock targets, watched apps, battery guards, and clamshell mode"
    public let category: ModuleCategory = .hardwareAndAudio
    public let symbolName = "cup.and.saucer"
    public let keywords: [String] = [
        "awake", "caffeinate", "amphetamine", "sleep", "display",
        "clamshell", "lid", "battery", "timer", "power", "screen"
    ]
    public let requiredPermissions: Set<SystemPermission> = []
    public let optionalPermissions: Set<SystemPermission> = [.systemHelper]
    public let supportsControlCenter = true
    public let defaultControlCenterPinned = true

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
            moduleName: "Keep Awake",
            actionTitle: "Toggle Keep Awake",
            usesCarbonEngine: true
        )
    ]

    public let state = KeepAwakeState()

    private weak var moduleContext: ModuleContext?
    private var config = KeepAwakeConfig()

    // IOPMAssertion tracking
    private var assertionID: IOPMAssertionID = 0
    private var hasAssertion = false
    private var activeAssertionPreventsDisplaySleep = true

    // Timers & observers
    private var countdownTimer: Timer?
    private var powerPollTimer: Timer?
    private var launchObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var powerRunLoopSource: CFRunLoopSource?
    private var powerCallbackUnmanaged: Unmanaged<PowerCallbackBox>?

    // Trigger overrides
    private var manualACOverride = false
    private var wasPluggedInLastCheck = true

    // Optional menu bar cup icon
    private var statusItem: NSStatusItem?
    private var statusTarget: KeepAwakeStatusBarTarget?

    public init() {}

    public func start(context: ModuleContext) async throws {
        moduleContext = context
        loadConfig(from: context.configStore)

        context.hotkeyRegistry.bindCarbonAction(id: "keepAwake.toggle") { [weak self] in
            self?.toggleManual(showHUD: true)
        }

        state.power = PowerSourceSnapshot.current()
        wasPluggedInLastCheck = state.power.isPluggedIn

        installWorkspaceObservers()
        installPowerSourceObserver()
        syncMenuBarItem()
        evaluateSmartTriggers()
    }

    public func stop() async {
        removeWorkspaceObservers()
        removePowerSourceObserver()
        stopCountdownTimer()
        removeMenuBarItem()
        moduleContext?.hotkeyRegistry.unbindCarbonAction(id: "keepAwake.toggle")

        state.isActive = false
        state.reason = nil
        state.endDate = nil
        state.remainingSeconds = nil
        releaseAssertion()

        // Guaranteed clamshell cleanup on stop
        if state.clamshellApplied || state.clamshellEnabled {
            _ = await moduleContext?.helperManager.setClamshellSleepDisabled(false)
            state.clamshellApplied = false
        }
    }

    public func reloadConfig(context: ModuleContext) async {
        let previousPreventDisplay = state.preventDisplaySleep
        loadConfig(from: context.configStore)

        // Immediately replace active IOPMAssertion when preventDisplaySleep changes live
        if hasAssertion && previousPreventDisplay != state.preventDisplaySleep {
            replaceAssertionForCurrentMode()
        }

        syncMenuBarItem()
        evaluateSmartTriggers()
        await syncClamshellOverride()
    }

    // MARK: - Config Persistence

    private func loadConfig(from store: ConfigStore) {
        var loaded = store.decodeModuleConfig(KeepAwakeConfig.self, moduleID: id, default: KeepAwakeConfig())
        // Migrate legacy watchedBundleIDs array if watchedApps is empty
        if loaded.watchedApps.isEmpty,
           let legacyBundleIDs = store.moduleValue(moduleID: id, key: "watchedBundleIDs")?.stringArrayValue,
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
        state.lowBatteryPercent = max(5, min(50, loaded.lowBatteryPercent))
        state.autoActivateOnAC = loaded.autoActivateOnAC
        state.clamshellEnabled = loaded.clamshellEnabled
        state.showMenuBarIcon = loaded.showMenuBarIcon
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
        moduleContext?.configStore.encodeModuleConfig(config, moduleID: id)
    }

    // MARK: - Public Controls

    public func toggleManual(showHUD: Bool = false) {
        if state.isActive {
            deactivateByUser(showHUD: showHUD)
        } else {
            activate(minutes: state.selectedMinutes, showHUD: showHUD)
        }
    }

    public func activate(minutes: Int, showHUD: Bool = false) {
        state.selectedMinutes = minutes
        state.snoozedBundleIDs.removeAll()
        manualACOverride = false

        let targetEndDate: Date? = minutes > 0 ? Date().addingTimeInterval(TimeInterval(minutes * 60)) : nil
        applyActiveSession(reason: .manual, endDate: targetEndDate)

        if showHUD {
            let subtitle: String
            if minutes == 0 {
                subtitle = "Indefinite"
            } else if minutes >= 60 && minutes % 60 == 0 {
                subtitle = "\(minutes / 60)h"
            } else {
                subtitle = "\(minutes)m"
            }
            HUDController.shared.show(symbol: "cup.and.saucer.fill", title: "Keep Awake On", subtitle: subtitle)
        }
    }

    public func activateUntil(clockDate: Date, showHUD: Bool = false) {
        let now = Date()
        let cal = Calendar.current
        let hm = cal.dateComponents([.hour, .minute], from: clockDate)
        var target = cal.date(
            bySettingHour: hm.hour ?? 0,
            minute: hm.minute ?? 0,
            second: 0,
            of: now
        ) ?? clockDate

        if target <= now.addingTimeInterval(30) {
            target = cal.date(byAdding: .day, value: 1, to: target) ?? target.addingTimeInterval(86_400)
        }

        state.snoozedBundleIDs.removeAll()
        manualACOverride = false
        applyActiveSession(reason: .manual, endDate: target)

        if showHUD {
            let formatted = target.formatted(date: .omitted, time: .shortened)
            HUDController.shared.show(symbol: "cup.and.saucer.fill", title: "Keep Awake On", subtitle: "Until \(formatted)")
        }
    }

    public func deactivateByUser(showHUD: Bool = false) {
        // Snooze all currently running watched apps so Keep Awake genuinely stays OFF until relaunch or manual re-enable
        let watchedIDs = Set(state.watchedApps.map(\.bundleID))
        for app in NSWorkspace.shared.runningApplications {
            if let bid = app.bundleIdentifier, watchedIDs.contains(bid) {
                state.snoozedBundleIDs.insert(bid)
            }
        }
        if state.autoActivateOnAC && state.power.isPluggedIn {
            manualACOverride = true
        }

        deactivateInternal()
        if showHUD {
            HUDController.shared.show(symbol: "cup.and.saucer", title: "Keep Awake Off")
        }
    }

    // MARK: - Settings Mutators

    public func setDefaultDuration(minutes: Int) {
        state.selectedMinutes = max(0, minutes)
        persistConfig()
    }

    public func setPreventDisplaySleep(_ prevent: Bool) {
        guard state.preventDisplaySleep != prevent else { return }
        state.preventDisplaySleep = prevent
        persistConfig()
        if hasAssertion {
            replaceAssertionForCurrentMode()
        }
    }

    public func setStopOnLowBattery(_ enabled: Bool) {
        state.stopOnLowBattery = enabled
        persistConfig()
        evaluateSmartTriggers()
    }

    public func setLowBatteryPercent(_ percent: Int) {
        state.lowBatteryPercent = max(5, min(50, percent))
        persistConfig()
        evaluateSmartTriggers()
    }

    public func setAutoActivateOnAC(_ enabled: Bool) {
        state.autoActivateOnAC = enabled
        if !enabled {
            manualACOverride = false
            if state.reason == .acPower {
                deactivateInternal()
            }
        }
        persistConfig()
        evaluateSmartTriggers()
    }

    public func setClamshellEnabled(_ enabled: Bool) {
        state.clamshellEnabled = enabled
        state.clamshellStatusMessage = nil
        persistConfig()
        Task { @MainActor [weak self] in
            await self?.syncClamshellOverride()
        }
    }

    public func setShowMenuBarIcon(_ show: Bool) {
        state.showMenuBarIcon = show
        persistConfig()
        syncMenuBarItem()
    }

    // MARK: - Watched Apps Management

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

    public func pickWatchedAppFromPanel() {
        let panel = NSOpenPanel()
        panel.title = "Choose Application to Keep Mac Awake"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            guard let bundle = Bundle(url: url),
                  let bid = bundle.bundleIdentifier else {
                continue
            }
            let appName = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? url.deletingPathExtension().lastPathComponent
            addWatchedApp(bundleID: bid, name: appName)
        }
    }

    public func runningCandidateApps() -> [WatchedAppItem] {
        let watched = Set(state.watchedApps.map(\.bundleID))
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> WatchedAppItem? in
                guard let bid = app.bundleIdentifier,
                      !watched.contains(bid),
                      seen.insert(bid).inserted else {
                    return nil
                }
                return WatchedAppItem(bundleID: bid, name: app.localizedName ?? bid)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func isAppRunning(bundleID: String) -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == bundleID }
    }

    public func appIcon(forBundleID bundleID: String) -> NSImage? {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return nil
    }

    private static func displayName(forBundleID bundleID: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return url.deletingPathExtension().lastPathComponent
        }
        return bundleID.split(separator: ".").last.map(String.init) ?? bundleID
    }

    // MARK: - Core Session & Assertion Lifecycle

    private func applyActiveSession(reason: KeepAwakeReason, endDate: Date?) {
        state.reason = reason
        state.isActive = true
        state.endDate = endDate
        acquireAssertionIfNeeded()

        if let endDate {
            state.remainingSeconds = max(0, Int(ceil(endDate.timeIntervalSinceNow)))
            startCountdownTimer()
        } else {
            stopCountdownTimer()
            state.remainingSeconds = nil
        }

        updateMenuBarIcon()
        Task { @MainActor [weak self] in
            await self?.syncClamshellOverride()
        }
    }

    private func deactivateInternal() {
        stopCountdownTimer()
        state.endDate = nil
        state.remainingSeconds = nil
        state.isActive = false
        state.reason = nil
        releaseAssertion()
        updateMenuBarIcon()
        Task { @MainActor [weak self] in
            await self?.syncClamshellOverride()
        }
    }

    private func startCountdownTimer() {
        stopCountdownTimer()
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.recomputeRemainingFromEndDate()
            }
        }
    }

    private func stopCountdownTimer() {
        countdownTimer?.invalidate()
        countdownTimer = nil
    }

    private func recomputeRemainingFromEndDate() {
        guard state.isActive, let endDate = state.endDate else {
            stopCountdownTimer()
            return
        }
        let rem = Int(ceil(endDate.timeIntervalSinceNow))
        if rem <= 0 {
            deactivateInternal()
            HUDController.shared.show(symbol: "cup.and.saucer", title: "Keep Awake Finished")
            evaluateSmartTriggers()
        } else {
            state.remainingSeconds = rem
            updateMenuBarIcon()
        }
    }

    private func acquireAssertionIfNeeded() {
        if hasAssertion {
            if activeAssertionPreventsDisplaySleep != state.preventDisplaySleep {
                replaceAssertionForCurrentMode()
            }
            return
        }
        let type: CFString = state.preventDisplaySleep
            ? (kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString)
            : (kIOPMAssertionTypePreventUserIdleSystemSleep as CFString)
        var newID: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            type,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Rig Keep Awake" as CFString,
            &newID
        )
        if result == kIOReturnSuccess {
            assertionID = newID
            hasAssertion = true
            activeAssertionPreventsDisplaySleep = state.preventDisplaySleep
        }
    }

    /// Creates the replacement assertion before releasing the previous one so sleep is never briefly re-allowed.
    private func replaceAssertionForCurrentMode() {
        let oldID = assertionID
        let hadOld = hasAssertion

        let type: CFString = state.preventDisplaySleep
            ? (kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString)
            : (kIOPMAssertionTypePreventUserIdleSystemSleep as CFString)
        var newID: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            type,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Rig Keep Awake" as CFString,
            &newID
        )
        if result == kIOReturnSuccess {
            assertionID = newID
            hasAssertion = true
            activeAssertionPreventsDisplaySleep = state.preventDisplaySleep
            if hadOld {
                IOPMAssertionRelease(oldID)
            }
        }
    }

    private func releaseAssertion() {
        guard hasAssertion else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
        hasAssertion = false
    }

    // MARK: - Clamshell Mode via RigSystemHelper

    private func syncClamshellOverride() async {
        guard let helper = moduleContext?.helperManager else { return }
        let shouldDisableClamshellSleep = state.isActive && state.clamshellEnabled
        if shouldDisableClamshellSleep == state.clamshellApplied {
            return
        }
        let (ok, message) = await helper.setClamshellSleepDisabled(shouldDisableClamshellSleep)
        if ok {
            state.clamshellApplied = shouldDisableClamshellSleep
            state.clamshellStatusMessage = nil
        } else {
            if !shouldDisableClamshellSleep {
                state.clamshellApplied = false
            }
            state.clamshellStatusMessage = message
        }
    }

    // MARK: - Workspace & Power Source Triggers

    private func installWorkspaceObservers() {
        removeWorkspaceObservers()
        let nc = NSWorkspace.shared.notificationCenter

        launchObserver = nc.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let launchedBundleID = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let bid = launchedBundleID {
                    // Relaunching a previously snoozed app clears its snooze
                    self.state.snoozedBundleIDs.remove(bid)
                }
                self.evaluateSmartTriggers()
            }
        }

        terminateObserver = nc.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let terminatedBundleID = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let bid = terminatedBundleID {
                    // Once the snoozed app exits, future launches will trigger Keep Awake again
                    self.state.snoozedBundleIDs.remove(bid)
                }
                self.evaluateSmartTriggers()
            }
        }

        wakeObserver = nc.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.recomputeRemainingFromEndDate()
                self?.handlePowerSourceChanged()
            }
        }
    }

    private func removeWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        if let o = launchObserver { nc.removeObserver(o); launchObserver = nil }
        if let o = terminateObserver { nc.removeObserver(o); terminateObserver = nil }
        if let o = wakeObserver { nc.removeObserver(o); wakeObserver = nil }
    }

    private func installPowerSourceObserver() {
        removePowerSourceObserver()
        let box = PowerCallbackBox { [weak self] in
            Task { @MainActor [weak self] in
                self?.handlePowerSourceChanged()
            }
        }
        let unmanaged = Unmanaged.passRetained(box)
        if let source = IOPSNotificationCreateRunLoopSource(rigPowerSourceCallback, unmanaged.toOpaque())?.takeRetainedValue() {
            powerCallbackUnmanaged = unmanaged
            powerRunLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        } else {
            unmanaged.release()
        }

        powerPollTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handlePowerSourceChanged()
            }
        }
    }

    private func removePowerSourceObserver() {
        powerPollTimer?.invalidate()
        powerPollTimer = nil
        if let source = powerRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
            powerRunLoopSource = nil
        }
        if let unmanaged = powerCallbackUnmanaged {
            unmanaged.release()
            powerCallbackUnmanaged = nil
        }
    }

    private func handlePowerSourceChanged() {
        let snapshot = PowerSourceSnapshot.current()
        let prevPlugged = wasPluggedInLastCheck
        state.power = snapshot
        wasPluggedInLastCheck = snapshot.isPluggedIn

        // If unplugged and later replugged, reset manual AC override
        if prevPlugged && !snapshot.isPluggedIn {
            manualACOverride = false
        }
        evaluateSmartTriggers()
    }

    private func evaluateSmartTriggers() {
        let power = state.power

        // 1. Low battery guard takes highest priority when on battery power
        if state.stopOnLowBattery && power.hasBattery && !power.isPluggedIn && power.batteryPercent <= state.lowBatteryPercent {
            if state.isActive {
                deactivateInternal()
                HUDController.shared.show(
                    symbol: "battery.25percent",
                    title: "Keep Awake Paused",
                    subtitle: "Battery reached \(power.batteryPercent)%"
                )
            }
            return
        }

        // If user started a manual timed/indefinite session, do not override it
        if state.isActive && state.reason == .manual {
            return
        }

        // 2. Watched Apps trigger (respecting manual snooze override)
        let runningByBundle = Dictionary(
            NSWorkspace.shared.runningApplications.compactMap { app -> (String, NSRunningApplication)? in
                guard let bid = app.bundleIdentifier else { return nil }
                return (bid, app)
            },
            uniquingKeysWith: { first, _ in first }
        )

        if let matchingWatched = state.watchedApps.first(where: { item in
            runningByBundle[item.bundleID] != nil && !state.snoozedBundleIDs.contains(item.bundleID)
        }) {
            let displayName = runningByBundle[matchingWatched.bundleID]?.localizedName ?? matchingWatched.name
            if !state.isActive || state.reason != .watchedApp(displayName) {
                applyActiveSession(reason: .watchedApp(displayName), endDate: nil)
            }
            return
        } else if case .watchedApp = state.reason {
            deactivateInternal()
        }

        // 3. Auto-activate while plugged into AC power
        if state.autoActivateOnAC && power.isPluggedIn && !manualACOverride {
            if !state.isActive {
                applyActiveSession(reason: .acPower, endDate: nil)
            }
        } else if state.reason == .acPower {
            deactivateInternal()
        }
    }

    // MARK: - Optional Menu Bar Status Item

    private func syncMenuBarItem() {
        if state.showMenuBarIcon {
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
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Keep Awake")
        button.imagePosition = .imageLeading
        if let label = state.compactMenuBarLabel {
            button.title = " \(label)"
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        } else {
            button.title = ""
        }
        button.toolTip = "Keep Awake: \(state.statusLabel) (Click to toggle)"
    }

    private func removeMenuBarItem() {
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
            statusTarget = nil
        }
    }

    // MARK: - Views

    public func makeSettingsView(context: ModuleContext) -> AnyView {
        AnyView(KeepAwakeSettingsView(module: self, state: state, context: context))
    }

    public func makeControlCenterSection(context: ModuleContext) -> AnyView? {
        AnyView(KeepAwakeControlSection(module: self, state: state, context: context))
    }
}

// MARK: - Control Center View

private struct KeepAwakeControlSection: View {
    let module: KeepAwakeModule
    let state: KeepAwakeState
    let context: ModuleContext

    private let presets: [(label: String, minutes: Int)] = [
        ("15m", 15), ("30m", 30), ("1h", 60), ("2h", 120), ("4h", 240), ("∞", 0)
    ]

    var body: some View {
        GroupedSection {
            SettingsRow("Keep Awake", subtitle: state.statusLabel) {
                HStack(spacing: 8) {
                    if state.clamshellApplied {
                        StatusBadge("Lid Open-Free", color: .orange)
                    }
                    Toggle("", isOn: Binding(
                        get: { state.isActive },
                        set: { on in
                            if on { module.activate(minutes: state.selectedMinutes) }
                            else { module.deactivateByUser() }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }

            HStack(spacing: 4) {
                ForEach(presets, id: \.minutes) { preset in
                    Button(preset.label) {
                        module.activate(minutes: preset.minutes)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(state.isActive && state.reason == .manual && state.selectedMinutes == preset.minutes ? .accentColor : nil)
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
        }
    }
}

// MARK: - Settings View

private struct KeepAwakeSettingsView: View {
    let module: KeepAwakeModule
    let state: KeepAwakeState
    let context: ModuleContext

    @State private var customMinutes: Int = 45
    @State private var untilClockTime: Date = Calendar.current.date(byAdding: .hour, value: 1, to: Date()) ?? Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Session & Timers
            GroupedSection("Session & Timers") {
                SettingsRow("Current Status", subtitle: state.statusLabel) {
                    HStack(spacing: 8) {
                        StatusBadge(state.isActive ? "Awake" : "Off", color: state.isActive ? .green : .secondary)
                        Button(state.isActive ? "Turn Off" : "Turn On") {
                            module.toggleManual()
                        }
                        .controlSize(.small)
                    }
                }

                InsetDivider()

                SettingsRow("Default Duration") {
                    Picker("", selection: Binding(
                        get: { state.selectedMinutes },
                        set: { module.setDefaultDuration(minutes: $0) }
                    )) {
                        Text("15 minutes").tag(15)
                        Text("30 minutes").tag(30)
                        Text("1 hour").tag(60)
                        Text("2 hours").tag(120)
                        Text("4 hours").tag(240)
                        Text("Indefinite").tag(0)
                    }
                    .labelsHidden()
                    .frame(width: 140)
                }

                InsetDivider()

                SettingsRow("Custom Duration", subtitle: "Start a one-off session for any number of minutes.") {
                    HStack(spacing: 8) {
                        Stepper("\(customMinutes) min", value: $customMinutes, in: 5...720, step: 5)
                            .monospacedDigit()
                        Button("Start") {
                            module.activate(minutes: customMinutes, showHUD: true)
                        }
                        .controlSize(.small)
                    }
                }

                InsetDivider()

                SettingsRow("Keep Awake Until Clock Time", subtitle: "Uses wall-clock target time with zero sleep drift.") {
                    HStack(spacing: 8) {
                        DatePicker("", selection: $untilClockTime, displayedComponents: .hourAndMinute)
                            .labelsHidden()
                            .frame(width: 90)
                        Button("Activate") {
                            module.activateUntil(clockDate: untilClockTime, showHUD: true)
                        }
                        .controlSize(.small)
                    }
                }

                InsetDivider()

                SettingsRow("Prevent Display Sleep", subtitle: "Keep screen lit as well as preventing system idle sleep. Updates active sessions immediately.") {
                    Toggle("", isOn: Binding(
                        get: { state.preventDisplaySleep },
                        set: { module.setPreventDisplaySleep($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                InsetDivider()

                SettingsRow("Global Shortcut") {
                    KeycapRecorder(
                        spec: Binding(
                            get: { context.configStore.hotkey(for: "keepAwake.toggle") },
                            set: { context.hotkeyRegistry.updateShortcut($0, for: "keepAwake.toggle") }
                        ),
                        host: context.host,
                        conflictText: context.hotkeyRegistry.conflictDescription(for: "keepAwake.toggle")
                    )
                }

                InsetDivider()

                SettingsRow("Menu Bar Cup Icon", subtitle: "Show a dedicated Keep Awake cup indicator and countdown in the menu bar.") {
                    Toggle("", isOn: Binding(
                        get: { state.showMenuBarIcon },
                        set: { module.setShowMenuBarIcon($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }

            // Watched Apps
            GroupedSection("Watched Applications") {
                SettingsRow(
                    "Auto-Activate for Apps",
                    subtitle: "Automatically stay awake while any listed app runs. Clicking Off snoozes running apps until they relaunch."
                ) {
                    HStack(spacing: 6) {
                        Menu("Add Running…") {
                            let candidates = module.runningCandidateApps()
                            if candidates.isEmpty {
                                Text("No additional running apps")
                            } else {
                                ForEach(candidates) { app in
                                    Button(app.name) {
                                        module.addWatchedApp(bundleID: app.bundleID, name: app.name)
                                    }
                                }
                            }
                        }
                        .controlSize(.small)

                        Button("Browse…") {
                            module.pickWatchedAppFromPanel()
                        }
                        .controlSize(.small)
                    }
                }

                if !state.watchedApps.isEmpty {
                    ForEach(state.watchedApps) { app in
                        InsetDivider()
                        HStack(spacing: 10) {
                            if let icon = module.appIcon(forBundleID: app.bundleID) {
                                Image(nsImage: icon)
                                    .resizable()
                                    .frame(width: 20, height: 20)
                            } else {
                                Image(systemName: "app.fill")
                                    .frame(width: 20, height: 20)
                                    .foregroundStyle(.secondary)
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 6) {
                                    Text(app.name)
                                        .font(.body)
                                    if state.snoozedBundleIDs.contains(app.bundleID) {
                                        StatusBadge("Snoozed", color: .orange)
                                    } else if module.isAppRunning(bundleID: app.bundleID) {
                                        StatusBadge("Running", color: .green)
                                    }
                                }
                                Text(app.bundleID)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                module.removeWatchedApp(bundleID: app.bundleID)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                    }
                }
            }

            // Smart Power Triggers
            GroupedSection("Smart Power Triggers") {
                SettingsRow(
                    "Auto-Stop on Low Battery",
                    subtitle: state.power.hasBattery
                        ? "Current battery: \(state.power.batteryPercent)% (\(state.power.isPluggedIn ? "Plugged in" : "On battery"))."
                        : "Automatically pauses Keep Awake on battery-powered Macs."
                ) {
                    Toggle("", isOn: Binding(
                        get: { state.stopOnLowBattery },
                        set: { module.setStopOnLowBattery($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                if state.stopOnLowBattery {
                    InsetDivider()
                    SettingsRow("Low Battery Threshold") {
                        Stepper("\(state.lowBatteryPercent)%", value: Binding(
                            get: { state.lowBatteryPercent },
                            set: { module.setLowBatteryPercent($0) }
                        ), in: 5...50, step: 5)
                        .monospacedDigit()
                    }
                }

                InsetDivider()

                SettingsRow(
                    "Auto-Activate on AC Power",
                    subtitle: "Keep your Mac awake automatically whenever connected to a power adapter."
                ) {
                    Toggle("", isOn: Binding(
                        get: { state.autoActivateOnAC },
                        set: { module.setAutoActivateOnAC($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }

            // Clamshell (Closed-Display) Mode
            GroupedSection("Closed-Display (Clamshell) Mode") {
                SettingsRow(
                    "System Helper Status",
                    subtitle: state.clamshellStatusMessage ?? "Privileged helper required to prevent sleep when the laptop lid is closed without an external monitor."
                ) {
                    HStack(spacing: 8) {
                        StatusBadge(
                            context.helperManager.status.displayLabel,
                            color: context.helperManager.status == .enabled ? .green : .orange
                        )
                        if context.helperManager.status != .enabled {
                            Button(context.helperManager.status == .requiresApproval ? "Approve Helper" : "Install Helper") {
                                context.helperManager.installOrApprove()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                }

                InsetDivider()

                SettingsRow(
                    "Allow Closed-Display While Awake",
                    subtitle: "Disables lid-close sleep while Keep Awake is active and always restores normal sleep when turned off."
                ) {
                    Toggle("", isOn: Binding(
                        get: { state.clamshellEnabled },
                        set: { module.setClamshellEnabled($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .disabled(context.helperManager.status != .enabled)
                }
            }
        }
        .onAppear {
            context.helperManager.refreshStatus()
        }
    }
}
