import CoreKit
import CoreUI
import SwiftUI

/// Modules that are turned on but not running, with the way to fix them. Without this
/// their controls and shortcuts just stop, and nothing in the panel says why.
struct AttentionCards: View {
    let host: ModuleHost

    var body: some View {
        ForEach(host.attentionItems) { item in
            switch item {
            case .permission(let permission, let modules):
                AttentionCard(
                    title: title(for: permission),
                    detail: .verbatim(modules.formatted(.list(type: .and))),
                    actionTitle: "Set Up…"
                ) {
                    host.permissionCenter.request(permission)
                }
            case .failed(let id, let name):
                AttentionCard(title: "\(name) didn\u{2019}t start", actionTitle: "Try Again") {
                    Task { await host.retry(moduleID: id) }
                }
            }
        }
    }

    private func title(for permission: SystemPermission) -> LocalizedStringResource {
        if permission == .accessibility && host.permissionCenter.accessibilityLimitedToSomeApps {
            return "Needs Accessibility access to all apps"
        }
        return "Needs \(permission.displayName) access"
    }
}

/// A problem at the top of the panel, with one button that deals with it.
struct AttentionCard: View {
    let title: LocalizedStringResource
    var detail: LocalizedStringResource?
    let actionTitle: LocalizedStringResource
    /// Nil when the card goes away only once the problem is solved. A card that can be
    /// dismissed is advice: its text is long, so the button goes below it.
    var onDismiss: (() -> Void)?
    let action: () -> Void

    var body: some View {
        HStack(alignment: onDismiss == nil ? .center : .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.callout.weight(.semibold))
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if onDismiss != nil {
                    actionButton
                        .padding(.top, 8)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if onDismiss == nil {
                actionButton
            }
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
            }
        }
        .controlSurface()
    }

    private var actionButton: some View {
        Button(action: action) { Text(actionTitle) }
            .controlSize(.small)
    }
}
