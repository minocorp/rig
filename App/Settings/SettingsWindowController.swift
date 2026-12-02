import AppKit
import SwiftUI
import CoreKit

@MainActor
final class SettingsWindowController {
    private let host: ModuleHost
    private let updater: SparkleUpdater
    private var window: NSWindow?

    init(host: ModuleHost, updater: SparkleUpdater) {
        self.host = host
        self.updater = updater
    }

    func show() {
        let win = ensureWindow()
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    private func ensureWindow() -> NSWindow {
        if let window {
            return window
        }
        let view = SettingsView(host: host, updater: updater)
        let hosting = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: hosting)
        win.title = "Rig Settings"
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        win.setContentSize(NSSize(width: 780, height: 540))
        win.center()
        win.isReleasedWhenClosed = false
        self.window = win
        return win
    }
}
