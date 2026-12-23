import AppKit
import SwiftUI
import UniformTypeIdentifiers
import CoreKit

public struct SettingsToggle: View {
    private let title: LocalizedStringResource
    @Binding private var isOn: Bool

    public init(_ title: LocalizedStringResource, isOn: Binding<Bool>) {
        self.title = title
        self._isOn = isOn
    }

    public var body: some View {
        Toggle(isOn: $isOn) { Text(title) }
            .toggleStyle(.switch)
            .controlSize(.mini)
    }
}

public struct SettingsSubToggle: View {
    private let title: LocalizedStringResource
    @Binding private var isOn: Bool

    public init(_ title: LocalizedStringResource, isOn: Binding<Bool>) {
        self.title = title
        self._isOn = isOn
    }

    public var body: some View {
        Toggle(isOn: $isOn) { Text(title) }
            .toggleStyle(.checkbox)
            .padding(.leading, 20)
    }
}

public struct SettingsNotice: View {
    public enum Severity {
        case warning
        case error

        var symbolName: String {
            switch self {
            case .warning: return "exclamationmark.triangle.fill"
            case .error: return "xmark.octagon.fill"
            }
        }

        var tint: Color {
            switch self {
            case .warning: return .orange
            case .error: return .red
            }
        }
    }

    private let message: LocalizedStringResource
    private let severity: Severity
    private let actionTitle: LocalizedStringResource?
    private let action: () -> Void

    public init(_ message: LocalizedStringResource, severity: Severity = .warning, actionTitle: LocalizedStringResource? = nil, action: @escaping () -> Void = {}) {
        self.message = message
        self.severity = severity
        self.actionTitle = actionTitle
        self.action = action
    }

    public var body: some View {
        HStack(spacing: 10) {
            Image(systemName: severity.symbolName)
                .foregroundStyle(severity.tint)
                .accessibilityHidden(true)
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            if let actionTitle {
                Button(action: action) { Text(actionTitle) }
            }
        }
    }
}

public struct PermissionNotice: View {
    private let permission: SystemPermission
    private let center: PermissionCenter

    public init(_ permission: SystemPermission, center: PermissionCenter) {
        self.permission = permission
        self.center = center
    }

    private var message: LocalizedStringResource {
        if permission == .accessibility && center.accessibilityLimitedToSomeApps {
            return "Needs Accessibility access to all apps"
        }
        return "Needs \(permission.displayName) access"
    }

    public var body: some View {
        SettingsNotice(message, actionTitle: "Open System Settings…") {
            center.request(permission)
        }
    }
}

public struct AppReference: Identifiable, Hashable, Sendable {
    public let bundleID: String
    public let name: String

    public var id: String { bundleID }

    @MainActor
    public init(bundleID: String, name: String? = nil) {
        self.bundleID = bundleID
        self.name = name ?? Self.displayName(for: bundleID)
    }

    @MainActor
    public var isInstalled: Bool { url != nil }

    @MainActor
    public var url: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    @MainActor
    public var icon: NSImage {
        guard let url else { return NSWorkspace.shared.icon(for: .application) }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    @MainActor
    public static func choose() -> AppReference? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK,
              let url = panel.url,
              let bundleID = Bundle(url: url)?.bundleIdentifier else { return nil }
        return AppReference(bundleID: bundleID, name: FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
    }

    @MainActor
    private static func displayName(for bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
}

public struct AppLabel: View {
    private let app: AppReference

    public init(_ app: AppReference) {
        self.app = app
    }

    public var body: some View {
        Label {
            Text(app.name)
        } icon: {
            Image(nsImage: app.icon)
                .resizable()
                .frame(width: 20, height: 20)
        }
    }
}

public struct AppListEditor: View {
    private let apps: [AppReference]
    private let onAdd: (AppReference) -> Void
    private let onRemove: (AppReference) -> Void

    public init(_ apps: [AppReference], onAdd: @escaping (AppReference) -> Void, onRemove: @escaping (AppReference) -> Void) {
        self.apps = apps
        self.onAdd = onAdd
        self.onRemove = onRemove
    }

    public var body: some View {
        ForEach(apps.filter(\.isInstalled)) { app in
            HStack {
                AppLabel(app)
                Spacer()
                RemoveButton { onRemove(app) }
            }
        }
        Button("Add App…") {
            if let app = AppReference.choose(), !apps.contains(where: { $0.bundleID == app.bundleID }) {
                onAdd(app)
            }
        }
    }
}

public struct RemoveButton: View {
    private let action: () -> Void

    public init(action: @escaping () -> Void) {
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: "minus.circle.fill")
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .help("Remove")
        .accessibilityLabel("Remove")
    }
}
