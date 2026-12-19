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

private struct KeepAwakeConfig: Codable, Equatable, Sendable {
    var defaultDurationMinutes: Int = 120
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

@MainActor
@Observable
public final class KeepAwakeState {
    public var isActive: Bool = false
    public var reason: KeepAwakeReason?
    public var selectedMinutes: Int = 120
    public var endDate: Date?
    public var remainingSeconds: Int?
    public var power: PowerSourceSnapshot = PowerSourceSnapshot.current()

    public var preventDisplaySleep: Bool = true
    public var watchedApps: [WatchedAppItem] = []
    public var snoozedBundleIDs: Set<String> = []
    public var stopOnLowBattery: Bool = true
    public var lowBatteryPercent: Int = 20
    public var autoActivateOnAC: Bool = false
    public var clamshellEnabled: Bool = false
    public var clamshellApplied: Bool = false
    public var showMenuBarIcon: Bool = false

    public var tileStatus: String {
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
            return "\(h)h\(m > 0 ? "\(m)m" : "")"
        }
        return "\(max(1, m))m"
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

@MainActor
public final class KeepAwakeModule: UtilityModule {
    public static let descriptor = ModuleDescriptor(
        id: RigModuleID.keepAwake,
        name: "Keep Awake",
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
            moduleName: "Keep Awake",
            actionTitle: "Toggle Keep Awake",
            usesCarbonEngine: true
        )
    ]

    public let state = KeepAwakeState()

    private weak var moduleContext: ModuleContext?
    private var config = KeepAwakeConfig()

    private var assertionID: IOPMAssertionID = 0
    private var hasAssertion = false
    private var activeAssertionPreventsDisplaySleep = true

    private var countdownTimer: Timer?
    private var powerPollTimer: Timer?
    private var launchObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var powerRunLoopSource: CFRunLoopSource?
    private var powerCallbackUnmanaged: Unmanaged<PowerCallbackBox>?

    private var manualACOverride = false
    private var wasPluggedInLastCheck = true

    private var statusItem: NSStatusItem?
    private var statusTarget: KeepAwakeStatusBarTarget?

    public init() {}

    public func start(_ rt: ModuleRuntime) async throws {
        let context = rt.context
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

    public func willStop(_ rt: ModuleRuntime) async {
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

        if state.clamshellApplied || state.clamshellEnabled {
            _ = await moduleContext?.helperManager.setClamshellSleepDisabled(false)
            state.clamshellApplied = false
        }
    }

    public func configDidChange(_ rt: ModuleRuntime) async {
        let context = rt.context
        let previousPreventDisplay = state.preventDisplaySleep
        loadConfig(from: context.configStore)

        if hasAssertion && previousPreventDisplay != state.preventDisplaySleep {
            replaceAssertionForCurrentMode()
        }

        syncMenuBarItem()
        evaluateSmartTriggers()
        await syncClamshellOverride()
    }

    private func loadConfig(from store: ConfigStore) {
        var loaded = store.decodeModuleConfig(KeepAwakeConfig.self, moduleID: id, default: KeepAwakeConfig())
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
                subtitle = "Indefinitely"
            } else if minutes >= 60 && minutes % 60 == 0 {
                subtitle = "\(minutes / 60)h"
            } else {
                subtitle = "\(minutes)m"
            }
            HUDController.shared.show(symbol: "cup.and.saucer.fill", title: "Keep Awake On", subtitle: subtitle)
        }
    }

    public func deactivateByUser(showHUD: Bool = false) {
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
            HUDController.shared.show(symbol: "cup.and.saucer", title: "Keep Awake Off")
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

    private func syncClamshellOverride() async {
        guard let helper = moduleContext?.helperManager else { return }
        let shouldDisableClamshellSleep = state.isActive && state.clamshellEnabled
        if shouldDisableClamshellSleep == state.clamshellApplied {
            return
        }
        let (ok, _) = await helper.setClamshellSleepDisabled(shouldDisableClamshellSleep)
        if ok {
            state.clamshellApplied = shouldDisableClamshellSleep
        } else if !shouldDisableClamshellSleep {
            state.clamshellApplied = false
        }
    }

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

        if prevPlugged && !snapshot.isPluggedIn {
            manualACOverride = false
        }
        evaluateSmartTriggers()
    }

    private func evaluateSmartTriggers() {
        let power = state.power

        if state.stopOnLowBattery && power.hasBattery && !power.isPluggedIn && power.batteryPercent <= state.lowBatteryPercent {
            if state.isActive {
                deactivateInternal()
                HUDController.shared.show(
                    symbol: "battery.25percent",
                    title: "Keep Awake Off",
                    subtitle: "Battery at \(power.batteryPercent)%"
                )
            }
            return
        }

        if state.isActive && state.reason == .manual {
            return
        }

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

        if state.autoActivateOnAC && power.isPluggedIn && !manualACOverride {
            if !state.isActive {
                applyActiveSession(reason: .acPower, endDate: nil)
            }
        } else if state.reason == .acPower {
            deactivateInternal()
        }
    }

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
            button.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize(for: .small), weight: .medium)
        } else {
            button.title = ""
        }
        button.toolTip = "Keep Awake"
    }

    private func removeMenuBarItem() {
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
            statusTarget = nil
        }
    }

    public func makeSettingsView(_ context: ModuleSettingsContext) -> AnyView {
        AnyView(KeepAwakeSettingsView(module: self, state: state, context: context))
    }

    public func makeControls(_ context: ModuleSettingsContext) -> [ControlCenterItem] {
        [ControlCenterItem(id: "keepAwake.tile") { KeepAwakeTile(module: self, state: state) }]
    }
}

private struct KeepAwakeTile: View {
    let module: KeepAwakeModule
    let state: KeepAwakeState

    private let durations: [(title: String, minutes: Int)] = [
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
    let context: ModuleContext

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
