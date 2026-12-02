import AppKit
import SwiftUI

/// Non-activating floating NSPanel that works cleanly over Full-Screen Spaces
/// without triggering Space switches, reuses its NSHostingView, and targets the active cursor screen.
@MainActor
public final class FloatingPanelController<Content: View> {
    private var panel: NSPanel?
    private var hostingView: NSHostingView<Content>?
    private var clickOutsideMonitor: Any?
    private var localKeyMonitor: Any?
    public var onDismiss: (() -> Void)?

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

    public func show(relativeTo anchorButton: NSStatusBarButton?, content: Content, size: NSSize, autoDismiss: Bool = true) {
        let p = ensurePanel(content: content, size: size)
        p.setContentSize(size)

        if let anchorButton, let buttonWindow = anchorButton.window {
            let buttonFrame = buttonWindow.convertToScreen(anchorButton.convert(anchorButton.bounds, to: nil))
            let screen = buttonWindow.screen ?? Self.screenUnderCursor() ?? NSScreen.main
            let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            var x = buttonFrame.maxX - size.width
            x = max(visibleFrame.minX + 8, min(x, visibleFrame.maxX - size.width - 8))
            let y = buttonFrame.minY - size.height - 6
            p.setFrameOrigin(NSPoint(x: x, y: max(visibleFrame.minY + 8, y)))
        } else if let screen = Self.screenUnderCursor() ?? NSScreen.main {
            let frame = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2))
        }

        p.orderFrontRegardless()
        if autoDismiss {
            installDismissMonitors()
        }
    }

    public func showCentered(content: Content, size: NSSize, autoDismiss: Bool = false, becomeKey: Bool = false) {
        let p = ensurePanel(content: content, size: size, activatesKey: becomeKey)
        p.setContentSize(size)
        if let screen = Self.screenUnderCursor() ?? NSScreen.main {
            let frame = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2))
        }
        if becomeKey {
            p.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            p.orderFrontRegardless()
        }
        if autoDismiss {
            installDismissMonitors()
        }
    }

    public func showAt(origin: NSPoint, content: Content, size: NSSize, autoDismiss: Bool = false, becomeKey: Bool = false) {
        let p = ensurePanel(content: content, size: size, activatesKey: becomeKey)
        p.setContentSize(size)
        let screen = Self.screenUnderCursor() ?? NSScreen.main
        if let vf = screen?.visibleFrame {
            let x = max(vf.minX + 8, min(origin.x, vf.maxX - size.width - 8))
            let y = max(vf.minY + 8, min(origin.y, vf.maxY - size.height - 8))
            p.setFrameOrigin(NSPoint(x: x, y: y))
        } else {
            p.setFrameOrigin(origin)
        }
        if becomeKey {
            p.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            p.orderFrontRegardless()
        }
        if autoDismiss {
            installDismissMonitors()
        }
    }

    public func update(content: Content, size: NSSize? = nil) {
        hostingView?.rootView = content
        if let size, let p = panel {
            p.setContentSize(size)
        }
    }

    public func hide() {
        let wasVisible = isVisible
        removeDismissMonitors()
        panel?.orderOut(nil)
        if wasVisible {
            onDismiss?()
        }
    }

    public static func screenUnderCursor() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
    }

    private func ensurePanel(content: Content, size: NSSize, activatesKey: Bool = false) -> NSPanel {
        if let existing = panel {
            if let hv = hostingView {
                hv.rootView = content
            } else {
                let hv = NSHostingView(rootView: content)
                hostingView = hv
                existing.contentView = hv
            }
            return existing
        }

        let mask: NSWindow.StyleMask = activatesKey
            ? [.borderless, .fullSizeContentView]
            : [.nonactivatingPanel, .borderless, .fullSizeContentView]

        let p = KeyablePanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: mask,
            backing: .buffered,
            defer: false
        )
        p.allowsKeyFocus = activatesKey
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.isMovable = false
        p.hidesOnDeactivate = false

        let hv = NSHostingView(rootView: content)
        hostingView = hv
        p.contentView = hv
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

private final class KeyablePanel: NSPanel {
    var allowsKeyFocus: Bool = false
    override var canBecomeKey: Bool { allowsKeyFocus }
    override var canBecomeMain: Bool { false }
}
