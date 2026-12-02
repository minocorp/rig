import AppKit
import SwiftUI

/// Lightweight native bezel HUD for display brightness, DDC volume, mic mute, and input source feedback.
@MainActor
public final class HUDController {
    public static let shared = HUDController()

    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?

    private init() {}

    public func show(symbol: String, title: String, value: Double? = nil, subtitle: String? = nil, duration: TimeInterval = 1.2) {
        dismissTask?.cancel()

        let content = HUDBezelView(symbol: symbol, title: title, value: value, subtitle: subtitle)
        let size = NSSize(width: value != nil ? 196 : 176, height: value != nil ? 96 : 74)

        let p = ensurePanel(size: size)
        p.contentView = NSHostingView(rootView: content)
        p.setContentSize(size)

        if let screen = FloatingPanelController<AnyView>.screenUnderCursor() ?? NSScreen.main {
            let vf = screen.visibleFrame
            let x = vf.midX - size.width / 2
            let y = vf.minY + 96
            p.setFrameOrigin(NSPoint(x: x, y: y))
        }

        p.alphaValue = 1.0
        p.orderFrontRegardless()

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
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.primary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            if let value {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.15))
                        Capsule()
                            .fill(Color.primary.opacity(0.85))
                            .frame(width: max(4, geo.size.width * min(1, max(0, value))))
                    }
                }
                .frame(height: 6)
                .padding(.horizontal, 14)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 0.5)
        )
    }
}
