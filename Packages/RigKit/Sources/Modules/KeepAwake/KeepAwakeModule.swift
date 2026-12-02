import AppKit
import IOKit.pwr_mgt
import SwiftUI
import Observation
import CoreKit
import CoreUI

@MainActor
@Observable
public final class KeepAwakeState {
    public var isActive: Bool = false
    public var selectedMinutes: Int = 120 // 0 = indefinite
    public var remainingSeconds: Int?
    public var activeBecauseOfApp: String?

    public var statusLabel: String {
        if let app = activeBecauseOfApp {
            return "Active while \(app) is running"
        }
        guard isActive else { return "Off" }
        guard let remainingSeconds else { return "Indefinite" }
        let h = remainingSeconds / 3600
        let m = (remainingSeconds % 3600) / 60
        if h > 0 {
            return "\(h)h \(m)m remaining"
        }
        return "\(max(1, m))m remaining"
    }
}

@MainActor
public final class KeepAwakeModule: UtilityModule {
    public let id = RigModuleID.keepAwake
    public let name = "Keep Awake"
    public let summary = "Keep the display or Mac awake on a timer or for chosen apps"
    public let requiredPermissions: Set<SystemPermission> = []

    public let state = KeepAwakeState()

    private var assertionID: IOPMAssertionID = 0
    private var hasAssertion = false
    private var countdownTimer: Timer?
    private var preventDisplaySleep = true
    private var watchedBundleIDs: Set<String> = []
    private var launchObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?

    public init() {}

    public func start(context: ModuleContext) async throws {
        loadSettings(from: context.configStore)

        context.hotkeyRegistry.registerDescriptor(
            HotkeyDescriptor(
                id: "keepAwake.toggle",
                moduleID: id,
                moduleName: name,
                actionTitle: "Toggle Keep Awake",
                usesCarbonEngine: true
            )
        )
        context.hotkeyRegistry.bindCarbonAction(id: "keepAwake.toggle") { [weak self] in
            self?.toggleManual()
        }

        installAppWatchers()
        evaluateWatchedApps()
    }

    public func stop() async {
        removeAppWatchers()
        deactivateManual()
        releaseAssertion()
    }

    public func reloadConfig(context: ModuleContext) async {
        loadSettings(from: context.configStore)
        evaluateWatchedApps()
    }

    private func loadSettings(from store: ConfigStore) {
        state.selectedMinutes = store.moduleValue(moduleID: id, key: "defaultDurationMinutes")?.intValue ?? 120
        preventDisplaySleep = store.moduleValue(moduleID: id, key: "preventDisplaySleep")?.boolValue ?? true
        watchedBundleIDs = Set(store.moduleValue(moduleID: id, key: "watchedBundleIDs")?.stringArrayValue ?? [])
    }

    public func toggleManual() {
        if state.isActive && state.activeBecauseOfApp == nil {
            deactivateManual()
        } else {
            activate(minutes: state.selectedMinutes)
        }
    }

    public func activate(minutes: Int) {
        state.selectedMinutes = minutes
        state.activeBecauseOfApp = nil
        state.isActive = true
        countdownTimer?.invalidate()
        countdownTimer = nil

        acquireAssertionIfNeeded()

        if minutes > 0 {
            state.remainingSeconds = minutes * 60
            countdownTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, let rem = self.state.remainingSeconds else { return }
                    let next = rem - 30
                    if next <= 0 {
                        self.deactivateManual()
                    } else {
                        self.state.remainingSeconds = next
                    }
                }
            }
        } else {
            state.remainingSeconds = nil
        }
    }

    public func deactivateManual() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        state.remainingSeconds = nil
        state.isActive = false
        state.activeBecauseOfApp = nil
        releaseAssertion()
        evaluateWatchedApps()
    }

    private func acquireAssertionIfNeeded() {
        guard !hasAssertion else { return }
        let type: CFString = preventDisplaySleep
            ? (kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString)
            : (kIOPMAssertionTypePreventUserIdleSystemSleep as CFString)
        let result = IOPMAssertionCreateWithName(
            type,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Rig Keep Awake" as CFString,
            &assertionID
        )
        hasAssertion = (result == kIOReturnSuccess)
    }

    private func releaseAssertion() {
        guard hasAssertion else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
        hasAssertion = false
    }

    private func installAppWatchers() {
        let nc = NSWorkspace.shared.notificationCenter
        launchObserver = nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.evaluateWatchedApps() }
        }
        terminateObserver = nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.evaluateWatchedApps() }
        }
    }

    private func removeAppWatchers() {
        let nc = NSWorkspace.shared.notificationCenter
        if let o = launchObserver { nc.removeObserver(o); launchObserver = nil }
        if let o = terminateObserver { nc.removeObserver(o); terminateObserver = nil }
    }

    private func evaluateWatchedApps() {
        guard !watchedBundleIDs.isEmpty else {
            if state.activeBecauseOfApp != nil {
                state.activeBecauseOfApp = nil
                state.isActive = false
                releaseAssertion()
            }
            return
        }
        if state.isActive && state.activeBecauseOfApp == nil {
            return
        }
        if let match = NSWorkspace.shared.runningApplications.first(where: {
            if let bid = $0.bundleIdentifier { return watchedBundleIDs.contains(bid) }
            return false
        }) {
            state.activeBecauseOfApp = match.localizedName ?? match.bundleIdentifier
            state.isActive = true
            acquireAssertionIfNeeded()
        } else if state.activeBecauseOfApp != nil {
            state.activeBecauseOfApp = nil
            state.isActive = false
            releaseAssertion()
        }
    }

    public func makeSettingsView(context: ModuleContext) -> AnyView {
        AnyView(KeepAwakeSettingsView(module: self, state: state, configStore: context.configStore))
    }

    public func makeControlCenterSection(context: ModuleContext) -> AnyView? {
        AnyView(KeepAwakeControlSection(module: self, state: state))
    }
}

private struct KeepAwakeControlSection: View {
    let module: KeepAwakeModule
    let state: KeepAwakeState

    private let presets: [(label: String, minutes: Int)] = [
        ("30m", 30), ("1h", 60), ("2h", 120), ("∞", 0)
    ]

    var body: some View {
        GroupedSection {
            SettingsRow("Keep Awake", subtitle: state.statusLabel) {
                Toggle("", isOn: Binding(
                    get: { state.isActive },
                    set: { on in
                        if on { module.activate(minutes: state.selectedMinutes) }
                        else { module.deactivateManual() }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }
            HStack(spacing: 4) {
                ForEach(presets, id: \.minutes) { preset in
                    Button(preset.label) {
                        module.activate(minutes: preset.minutes)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(state.isActive && state.selectedMinutes == preset.minutes ? .accentColor : nil)
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
        }
    }
}

private struct KeepAwakeSettingsView: View {
    let module: KeepAwakeModule
    let state: KeepAwakeState
    let configStore: ConfigStore

    private var defaultMinutes: Int {
        configStore.moduleValue(moduleID: RigModuleID.keepAwake, key: "defaultDurationMinutes")?.intValue ?? 120
    }

    private var preventDisplay: Bool {
        configStore.moduleValue(moduleID: RigModuleID.keepAwake, key: "preventDisplaySleep")?.boolValue ?? true
    }

    var body: some View {
        GroupedSection {
            SettingsRow("Default duration") {
                Picker("", selection: Binding(
                    get: { defaultMinutes },
                    set: {
                        configStore.setModuleValue(moduleID: RigModuleID.keepAwake, key: "defaultDurationMinutes", value: .number(Double($0)))
                        state.selectedMinutes = $0
                    }
                )) {
                    Text("30 minutes").tag(30)
                    Text("1 hour").tag(60)
                    Text("2 hours").tag(120)
                    Text("Indefinite").tag(0)
                }
                .labelsHidden()
                .frame(width: 120)
            }
            InsetDivider()
            SettingsRow("Prevent display sleep as well as system sleep") {
                Toggle("", isOn: Binding(
                    get: { preventDisplay },
                    set: { configStore.setModuleValue(moduleID: RigModuleID.keepAwake, key: "preventDisplaySleep", value: .bool($0)) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }
        }
    }
}
