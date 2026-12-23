import AppKit
import CoreKit
import SwiftUI

/// The short bezel for something that worked. Failures use `NoticeController`.
@MainActor
public final class HUDController {
    public static let shared = HUDController()

    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?

    private init() {}

    public func show(symbol: String, title: LocalizedStringResource, value: Double? = nil, subtitle: LocalizedStringResource? = nil, duration: TimeInterval = 1.2) {
        dismissTask?.cancel()
        let title = String(localized: title)
        let subtitle = subtitle.map { String(localized: $0) }

        let content = HUDBezelView(symbol: symbol, title: title, value: value, subtitle: subtitle)
        let size = NSSize(width: value != nil ? 196 : 176, height: value != nil ? 96 : 74)

        let p = ensurePanel(size: size)
        p.contentView = NSHostingView(rootView: content)
        p.setContentSize(size)

        if let screen = FloatingPanelController<AnyView>.screenUnderCursor() ?? NSScreen.main {
            let vf = screen.visibleFrame
            let x = vf.midX - size.width / 2
            var y = vf.minY + 96
            if let notice = NoticeController.shared.frame, screen.frame.intersects(notice) {
                y = max(y, notice.maxY + 12)
            }
            p.setFrameOrigin(NSPoint(x: x, y: y))
        }

        p.alphaValue = 1.0
        p.orderFrontRegardless()
        // Values change with every key press; reading each one would never end.
        if value == nil {
            Announcer.announce([title, subtitle])
        }

        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(duration * 1000)))
            guard !Task.isCancelled else { return }
            guard let self else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                self.panel?.animator().alphaValue = 0.0
            } completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.panel?.orderOut(nil)
                }
            }
        }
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
        p.ignoresMouseEvents = true
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        self.panel = p
        return p
    }
}

private struct HUDBezelView: View {
    let symbol: String
    let title: String
    let value: Double?
    let subtitle: String?

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.title3.weight(.semibold))
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .font(.headline)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
            }
            if let value {
                ProgressView(value: min(1, max(0, value)))
                    .progressViewStyle(.linear)
                    .tint(.primary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .panelSurface()
    }
}
