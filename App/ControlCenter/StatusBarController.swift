import AppKit
import SwiftUI
import CoreKit
import CoreUI

@MainActor
final class StatusBarController: NSObject {
    private let host: ModuleHost
    private let recovery: RecoveryCenter
    private let onOpenSettings: () -> Void
    private let onShowRecovery: () -> Void
    private let panelController = FloatingPanelController<ControlCenterView>()
    private var statusItem: NSStatusItem?

    init(host: ModuleHost, recovery: RecoveryCenter, onOpenSettings: @escaping () -> Void, onShowRecovery: @escaping () -> Void) {
        self.host = host
        self.recovery = recovery
        self.onOpenSettings = onOpenSettings
        self.onShowRecovery = onShowRecovery
        super.init()
        setupStatusItem()
        observeAttention()
        // The panel itself never activates Rig, so this is a window of ours the user turned
        // to, such as App Uninstaller opened from the panel. It would sit on top of it.
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowBecameMain), name: NSWindow.didBecomeMainNotification, object: nil
        )
    }

    @objc private func windowBecameMain() {
        panelController.hide()
    }

    func hideControlCenter() {
        panelController.hide()
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "ai.minocorp.rig.main"
        if let button = item.button {
            button.image = Self.icon(needsAttention: false)
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
    }

    // MARK: Warning dot (§2.4)

    /// Redraws the icon whenever recovery needs the user's attention or stops needing it.
    private func observeAttention() {
        let needsAttention = withObservationTracking {
            recovery.needsAttention
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeAttention() }
        }
        statusItem?.button?.image = Self.icon(needsAttention: needsAttention)
    }

    /// The grid symbol, with a dot in the top right corner after a recovery, a quarantine
    /// or safe mode. Still a template image, so it follows the menu bar's appearance; a
    /// cleared ring keeps the dot apart from the symbol.
    private static func icon(needsAttention: Bool) -> NSImage? {
        let description = needsAttention ? String(localized: "Rig, needs attention") : "Rig"
        guard let base = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: description) else { return nil }
        guard needsAttention else {
            base.isTemplate = true
            return base
        }
        let size = base.size
        let diameter = max(5, size.height * 0.42)
        let ring: CGFloat = 1.5
        let image = NSImage(size: size, flipped: false) { rect in
            base.draw(in: rect)
            let dot = NSRect(x: rect.maxX - diameter, y: rect.maxY - diameter, width: diameter, height: diameter)
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: dot.insetBy(dx: -ring, dy: -ring)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSColor.black.setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = description
        return image
    }

    @objc private func statusItemClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showMenu()
        } else {
            toggleControlCenter()
        }
    }

    private func showMenu() {
        panelController.hide()
        let menu = NSMenu()
        let modules = ModuleMenu.items(for: host)
        if !modules.isEmpty {
            modules.forEach(menu.addItem)
            menu.addItem(.separator())
        }
        let settings = NSMenuItem(title: String(localized: "Settings…"), action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: String(localized: "Quit Rig"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func openSettings() {
        panelController.hide()
        onOpenSettings()
    }

    private func toggleControlCenter() {
        if panelController.isVisible {
            panelController.hide()
        } else {
            showControlCenter()
        }
    }

    func showControlCenter() {
        let view = ControlCenterView(
            host: host,
            recovery: recovery,
            onOpenSettings: { [weak self] in self?.openSettings() },
            onShowRecovery: { [weak self] in
                self?.panelController.hide()
                self?.onShowRecovery()
            },
            onSizeChange: { [weak self] size in
                self?.panelController.resizeKeepingTopEdge(to: NSSize(width: size.width, height: size.height))
            }
        )
        let size = NSHostingView(rootView: view).fittingSize
        panelController.show(relativeTo: statusItem?.button, content: view, size: size)
    }
}
