import AppKit
import CoreKit
import SwiftUI

/// A message the user can act on: something failed, or something big can be undone. Unlike
/// `HUDController`'s bezel it takes clicks and, unless it has a duration, stays until it is
/// closed, because a failure that disappears by itself is easy to miss. One at a time: a
/// newer notice replaces the older one.
@MainActor
public final class NoticeController {
    public static let shared = NoticeController()

    public struct Action {
        let title: LocalizedStringResource
        let handler: @MainActor () -> Void

        public init(_ title: LocalizedStringResource, handler: @escaping @MainActor () -> Void) {
            self.title = title
            self.handler = handler
        }
    }

    private let panel = FloatingPanelController<NoticeView>(acceptsKeyFocus: true)
    private var expiry: Task<Void, Never>?

    private init() {}

    /// Where the notice is, so the bezel can stay clear of it.
    var frame: NSRect? { panel.isVisible ? panel.frame : nil }

    public func show(
        symbol: String = "exclamationmark.triangle.fill",
        title: LocalizedStringResource,
        detail: LocalizedStringResource? = nil,
        action: Action? = nil,
        duration: Duration? = nil
    ) {
        expiry?.cancel()
        let title = String(localized: title)
        let detail = detail.map { String(localized: $0) }
        let view = NoticeView(
            symbol: symbol,
            title: title,
            detail: detail,
            actionTitle: action.map { String(localized: $0.title) },
            onAction: { [weak self] in
                self?.dismiss()
                action?.handler()
            },
            onClose: { [weak self] in self?.dismiss() }
        )
        let size = NSHostingView(rootView: view).fittingSize
        if let area = FloatingPanelController<NoticeView>.screenUnderCursor()?.visibleFrame {
            panel.showAt(origin: NSPoint(x: area.midX - size.width / 2, y: area.minY + 24), content: view, size: size)
        }
        Announcer.announce([title, detail], priority: .high)

        guard let duration else { return }
        expiry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            // Never take it away from under the pointer.
            while !Task.isCancelled, let frame = self?.frame, frame.contains(NSEvent.mouseLocation) {
                try? await Task.sleep(for: .seconds(1))
            }
            guard !Task.isCancelled else { return }
            self?.panel.hide()
        }
    }

    public func dismiss() {
        expiry?.cancel()
        expiry = nil
        panel.hide()
    }
}

public extension NoticeController {
    /// The usual failure: what did not work, and why.
    func showFailure(_ title: LocalizedStringResource, _ error: any Error) {
        show(title: title, detail: .verbatim(error.localizedDescription))
    }
}

struct NoticeView: View {
    let symbol: String
    let title: String
    let detail: String?
    let actionTitle: String?
    let onAction: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(symbol.hasPrefix("exclamationmark") ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.headline)
                if let detail {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
            .frame(maxWidth: 300, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            if let actionTitle {
                Button(actionTitle, action: onAction)
            }
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(4)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Close")
            .accessibilityLabel("Close")
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.vertical, 12)
        .fixedSize()
        .panelSurface()
        .onExitCommand(perform: onClose)
    }
}
