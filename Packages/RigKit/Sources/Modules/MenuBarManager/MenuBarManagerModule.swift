import AppKit
import SwiftUI
import Observation
import CoreKit
import CoreUI

@MainActor
@Observable
public final class MenuBarState {
    public var isCollapsed: Bool = false
}

@MainActor
public final class MenuBarManagerModule: UtilityModule {
    public let id = RigModuleID.menuBar
    public let name = "Menu Bar"
    public let summary = "Hide icons to the left of the divider and reveal them on click"
    public let requiredPermissions: Set<SystemPermission> = []

    public let state = MenuBarState()

    private var toggleItem: NSStatusItem?
    private var dividerItem: NSStatusItem?
    private var autoCollapseSeconds: Double = 10
    private var autoCollapseTimer: Timer?

    private static let collapsedDividerLength: CGFloat = 10_000
    private static let expandedDividerLength: CGFloat = 16

    public init() {}

    public func start(context: ModuleContext) async throws {
        loadSettings(from: context.configStore)

        let toggle = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        toggle.autosaveName = "ai.minocorp.rig.menubar.toggle"
        if let button = toggle.button {
            button.target = self
            button.action = #selector(toggleClicked)
            button.toolTip = "Hide or show icons left of the divider"
        }
        self.toggleItem = toggle

        let divider = NSStatusBar.system.statusItem(withLength: Self.expandedDividerLength)
        divider.autosaveName = "ai.minocorp.rig.menubar.divider"
        if let button = divider.button {
            button.title = "│"
            button.isEnabled = false
        }
        self.dividerItem = divider

        // Start expanded so the user can see the divider and Command-drag it into place.
        setCollapsed(false, scheduleAutoCollapse: false)
    }

    public func stop() async {
        autoCollapseTimer?.invalidate()
        autoCollapseTimer = nil
        state.isCollapsed = false
        if let dividerItem {
            NSStatusBar.system.removeStatusItem(dividerItem)
            self.dividerItem = nil
        }
        if let toggleItem {
            NSStatusBar.system.removeStatusItem(toggleItem)
            self.toggleItem = nil
        }
    }

    public func reloadConfig(context: ModuleContext) async {
        loadSettings(from: context.configStore)
    }

    private func loadSettings(from store: ConfigStore) {
        autoCollapseSeconds = store.moduleValue(moduleID: id, key: "autoCollapseSeconds")?.doubleValue ?? 10
    }

    @objc private func toggleClicked() {
        setCollapsed(!state.isCollapsed, scheduleAutoCollapse: true)
    }

    public func setCollapsed(_ collapsed: Bool, scheduleAutoCollapse: Bool = true) {
        state.isCollapsed = collapsed
        autoCollapseTimer?.invalidate()
        autoCollapseTimer = nil

        dividerItem?.length = collapsed ? Self.collapsedDividerLength : Self.expandedDividerLength
        if let button = toggleItem?.button {
            let symbolName = collapsed ? "chevron.left" : "chevron.right"
            button.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Menu Bar")
            button.image?.isTemplate = true
        }

        if !collapsed && scheduleAutoCollapse && autoCollapseSeconds > 0 {
            autoCollapseTimer = Timer.scheduledTimer(withTimeInterval: autoCollapseSeconds, repeats: false) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.setCollapsed(true, scheduleAutoCollapse: false)
                }
            }
        }
    }

    public func makeSettingsView(context: ModuleContext) -> AnyView {
        AnyView(MenuBarSettingsView(module: self, state: state, configStore: context.configStore))
    }

    public func makeControlCenterSection(context: ModuleContext) -> AnyView? {
        AnyView(MenuBarControlSection(module: self, state: state))
    }
}

private struct MenuBarControlSection: View {
    let module: MenuBarManagerModule
    let state: MenuBarState

    var body: some View {
        GroupedSection {
            SettingsRow("Menu Bar Icons", subtitle: state.isCollapsed ? "Hidden" : "Visible") {
                Button(state.isCollapsed ? "Show" : "Hide") {
                    module.setCollapsed(!state.isCollapsed, scheduleAutoCollapse: true)
                }
                .controlSize(.small)
            }
        }
    }
}

private struct MenuBarSettingsView: View {
    let module: MenuBarManagerModule
    let state: MenuBarState
    let configStore: ConfigStore

    private var autoCollapse: Double {
        configStore.moduleValue(moduleID: RigModuleID.menuBar, key: "autoCollapseSeconds")?.doubleValue ?? 10
    }

    var body: some View {
        GroupedSection {
            SettingsRow(
                "How to hide icons",
                subtitle: "Hold Command and drag the │ divider to the right of the icons you want to hide, then click Hide."
            ) {
                Button(state.isCollapsed ? "Show Icons" : "Hide Icons") {
                    module.setCollapsed(!state.isCollapsed, scheduleAutoCollapse: false)
                }
                .controlSize(.small)
            }
            InsetDivider()
            SettingsRow("Auto-hide after revealing") {
                Picker("", selection: Binding(
                    get: { Int(autoCollapse) },
                    set: { configStore.setModuleValue(moduleID: RigModuleID.menuBar, key: "autoCollapseSeconds", value: .number(Double($0))) }
                )) {
                    Text("Manual").tag(0)
                    Text("5 seconds").tag(5)
                    Text("10 seconds").tag(10)
                    Text("30 seconds").tag(30)
                }
                .labelsHidden()
                .frame(width: 120)
            }
            InsetDivider()
            SettingsRow("macOS Menu Bar Settings", subtitle: "Permanently turn off unused app icons in System Settings.") {
                Button("Open") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .controlSize(.small)
            }
        }
    }
}
