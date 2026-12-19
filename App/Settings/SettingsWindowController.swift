import AppKit
import SwiftUI
import CoreKit

enum SettingsPane: Int, CaseIterable {
    case general
    case modules
    case shortcuts
    case permissions
    case recovery

    var title: String {
        switch self {
        case .general: return "General"
        case .modules: return "Modules"
        case .shortcuts: return "Shortcuts"
        case .permissions: return "Permissions"
        case .recovery: return "Recovery"
        }
    }

    var symbolName: String {
        switch self {
        case .general: return "gearshape"
        case .modules: return "square.grid.2x2"
        case .shortcuts: return "command"
        case .permissions: return "hand.raised"
        case .recovery: return "bandage"
        }
    }
}

@MainActor
@Observable
final class SettingsNavigator {
    var selectedModuleID: String?
    var shortcutQuery = ""
    @ObservationIgnored var selectPane: (SettingsPane) -> Void = { _ in }

    func showShortcuts(for module: any UtilityModule) {
        shortcutQuery = module.name
        selectPane(.shortcuts)
    }
}

@MainActor
final class SettingsWindowController {
    private let host: ModuleHost
    private let updater: SparkleUpdater
    private let recovery: RecoveryCenter
    private let navigator = SettingsNavigator()
    private var window: NSWindow?
    private var tabs: SettingsTabViewController?

    init(host: ModuleHost, updater: SparkleUpdater, recovery: RecoveryCenter) {
        self.host = host
        self.updater = updater
        self.recovery = recovery
        navigator.selectedModuleID = host.modules.first?.id
    }

    func show(_ pane: SettingsPane? = nil) {
        let window = ensureWindow()
        if let pane {
            tabs?.select(pane)
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func ensureWindow() -> NSWindow {
        if let window { return window }

        let tabs = SettingsTabViewController()
        tabs.tabStyle = .toolbar
        for pane in SettingsPane.allCases {
            let controller = NSHostingController(rootView: rootView(for: pane))
            controller.sizingOptions = [.preferredContentSize]
            controller.title = pane.title
            let item = NSTabViewItem(viewController: controller)
            item.label = pane.title
            item.image = NSImage(systemSymbolName: pane.symbolName, accessibilityDescription: pane.title)
            tabs.addTabViewItem(item)
        }
        tabs.restoreLastPane()
        navigator.selectPane = { [weak tabs] pane in tabs?.select(pane) }

        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.center()
        self.tabs = tabs
        self.window = window
        return window
    }

    private func rootView(for pane: SettingsPane) -> AnyView {
        switch pane {
        case .general: return AnyView(GeneralPane(host: host, updater: updater))
        case .modules: return AnyView(ModulesPane(host: host, navigator: navigator))
        case .shortcuts: return AnyView(ShortcutsPane(host: host, navigator: navigator))
        case .permissions: return AnyView(PermissionsPane(host: host))
        case .recovery: return AnyView(RecoveryPane(recovery: recovery))
        }
    }
}

final class SettingsTabViewController: NSTabViewController {
    private static let lastPaneKey = "SettingsLastPane"

    func select(_ pane: SettingsPane) {
        selectedTabViewItemIndex = pane.rawValue
    }

    func restoreLastPane() {
        let index = UserDefaults.standard.integer(forKey: Self.lastPaneKey)
        selectedTabViewItemIndex = SettingsPane(rawValue: index)?.rawValue ?? 0
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        UserDefaults.standard.set(selectedTabViewItemIndex, forKey: Self.lastPaneKey)
    }
}
