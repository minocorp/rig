import AppKit
import SwiftUI
import CoreKit
import CoreUI

@MainActor
final class StatusBarController {
    private let host: ModuleHost
    private let onOpenSettings: () -> Void
    private let panelController = FloatingPanelController<ControlCenterView>()
    private var statusItem: NSStatusItem?

    init(host: ModuleHost, onOpenSettings: @escaping () -> Void) {
        self.host = host
        self.onOpenSettings = onOpenSettings
        setupStatusItem()
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "ai.minocorp.rig.main"
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: "Rig")
            button.image?.isTemplate = true
            button.target = self
            button.action = #selector(toggleControlCenter)
        }
        self.statusItem = item
    }

    @objc private func toggleControlCenter() {
        if panelController.isVisible {
            panelController.hide()
            return
        }
        let view = ControlCenterView(
            host: host,
            onOpenSettings: { [weak self] in
                self?.panelController.hide()
                self?.onOpenSettings()
            },
            onQuit: {
                NSApp.terminate(nil)
            }
        )
        let hosting = NSHostingView(rootView: view)
        let fitting = hosting.fittingSize
        let size = NSSize(width: 320, height: max(140, min(580, fitting.height)))
        panelController.show(relativeTo: statusItem?.button, content: view, size: size)
    }

    func hideControlCenter() {
        panelController.hide()
    }
}
