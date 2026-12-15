import AppKit
import SwiftUI
import CoreKit
import CoreUI

@MainActor
final class StatusBarController: NSObject {
    private let host: ModuleHost
    private let onOpenSettings: () -> Void
    private let panelController = FloatingPanelController<ControlCenterView>()
    private var statusItem: NSStatusItem?

    init(host: ModuleHost, onOpenSettings: @escaping () -> Void) {
        self.host = host
        self.onOpenSettings = onOpenSettings
        super.init()
        setupStatusItem()
    }

    func hideControlCenter() {
        panelController.hide()
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "ai.minocorp.rig.main"
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: "Rig")
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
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
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Rig", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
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
            return
        }
        let view = ControlCenterView(
            host: host,
            onOpenSettings: { [weak self] in self?.openSettings() },
            onSizeChange: { [weak self] size in
                self?.panelController.resizeKeepingTopEdge(to: NSSize(width: size.width, height: size.height))
            }
        )
        let size = NSHostingView(rootView: view).fittingSize
        panelController.show(relativeTo: statusItem?.button, content: view, size: size)
    }
}
