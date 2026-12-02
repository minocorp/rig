import AppKit
import SwiftUI

/// Non-activating floating NSPanel that works reliably over Full-Screen Spaces
/// without triggering Space switches (unlike NSPopover).
@MainActor
public final class FloatingPanelController<Content: View> {
    private var panel: NSPanel?
    private var clickOutsideMonitor: Any?
    private var localKeyMonitor: Any?

    public var isVisible: Bool {
        panel?.isVisible ?? false
    }

    public init() {}

    public func toggle(relativeTo anchorButton: NSStatusBarButton?, content: Content, size: NSSize) {
        if isVisible {
            hide()
        } else {
            show(relativeTo: anchorButton, content: content, size: size)
        }
    }

    public func show(relativeTo anchorButton: NSStatusBarButton?, content: Content, size: NSSize) {
        let p = ensurePanel(size: size)
        p.contentView = NSHostingView(rootView: content)
        p.setContentSize(size)

        if let anchorButton, let buttonWindow = anchorButton.window {
            let buttonFrame = buttonWindow.convertToScreen(anchorButton.convert(anchorButton.bounds, to: nil))
            let screen = buttonWindow.screen ?? NSScreen.main
            let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            var x = buttonFrame.maxX - size.width
            x = max(visibleFrame.minX + 8, min(x, visibleFrame.maxX - size.width - 8))
            let y = buttonFrame.minY - size.height - 6
            p.setFrameOrigin(NSPoint(x: x, y: max(visibleFrame.minY + 8, y)))
        } else if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            let x = frame.midX - size.width / 2
            let y = frame.midY - size.height / 2
            p.setFrameOrigin(NSPoint(x: x, y: y))
        }

        p.orderFrontRegardless()
        installDismissMonitors()
    }

    public func showCentered(content: Content, size: NSSize) {
        let p = ensurePanel(size: size)
        p.contentView = NSHostingView(rootView: content)
        p.setContentSize(size)
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2))
        }
        p.orderFrontRegardless()
    }

    public func hide() {
        removeDismissMonitors()
        panel?.orderOut(nil)
    }

    private func ensurePanel(size: NSSize) -> NSPanel {
        if let existing = panel {
            return existing
        }
        let p = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.isMovable = false
        p.hidesOnDeactivate = false
        self.panel = p
        return p
    }

    private func installDismissMonitors() {
        removeDismissMonitors()
        clickOutsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.hide()
            }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                self?.hide()
                return nil
            }
            return event
        }
    }

    private func removeDismissMonitors() {
        if let m = clickOutsideMonitor {
            NSEvent.removeMonitor(m)
            clickOutsideMonitor = nil
        }
        if let m = localKeyMonitor {
            NSEvent.removeMonitor(m)
            localKeyMonitor = nil
        }
    }
}
