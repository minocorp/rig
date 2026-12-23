import AppKit
import CoreKit

/// The tools in the menu bar icon's right-click menu: every action that has a shortcut,
/// with that shortcut next to it, so it can be used, and learned, without knowing the keys.
@MainActor
enum ModuleMenu {
    static func items(for host: ModuleHost) -> [NSMenuItem] {
        host.modules.compactMap { module in
            guard host.configStore.isModuleEnabled(module.id) else { return nil }
            let entries = entries(for: module, host: host)
            guard !entries.isEmpty else { return nil }
            let item = NSMenuItem(title: module.name, action: nil, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: module.symbolName, accessibilityDescription: nil)
            let submenu = NSMenu(title: module.name)
            submenu.items = entries
            item.submenu = submenu
            return item
        }
    }

    private static func entries(for module: any UtilityModule, host: ModuleHost) -> [NSMenuItem] {
        if case .needsPermission(let missing) = host.state(for: module.id) {
            return SystemPermission.allCases.filter(missing.contains).map { permission in
                ActionMenuItem(String(localized: "Allow \(permission.displayName)…")) {
                    host.permissionCenter.request(permission)
                }
            }
        }
        let registry = host.hotkeyRegistry
        return registry.descriptors
            .filter { $0.moduleID == module.id && registry.canPerform($0.id) }
            .map { descriptor in
                let item = ActionMenuItem(descriptor.actionTitle) { [weak registry] in
                    // Let the menu fade out first, or a screenshot would include it.
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(250))
                        registry?.perform(descriptor.id)
                    }
                }
                if let shortcut = host.configStore.hotkey(for: descriptor.id)?.menuKeyEquivalent {
                    item.keyEquivalent = shortcut.key
                    item.keyEquivalentModifierMask = shortcut.modifiers
                }
                return item
            }
    }
}

private final class ActionMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(_ title: String, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        // rig-allow: fatal-error required by NSCoding, never called
        fatalError("not supported")
    }

    @MainActor @objc private func run() {
        handler()
    }
}
