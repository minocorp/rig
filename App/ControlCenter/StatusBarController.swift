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
        let size = NSSize(width: 292, height: max(120, min(520, fitting.height)))
        panelController.toggle(relativeTo: statusItem?.button, content: view, size: size)
    }

    func hideControlCenter() {
        panelController.hide()
    }
}
