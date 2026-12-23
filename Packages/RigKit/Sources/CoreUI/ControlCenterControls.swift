import SwiftUI

public extension View {
    func controlSurface() -> some View {
        padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 14, style: .continuous))
    }
}

public struct ControlCard<Accessory: View, Content: View>: View {
    private let title: LocalizedStringResource?
    private let accessory: Accessory
    private let content: Content

    public init(_ title: LocalizedStringResource? = nil, @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.title = title
        self.accessory = accessory()
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                HStack {
                    Text(title)
                        .font(.callout.weight(.semibold))
                    Spacer()
                    accessory
                }
            }
            content
        }
        .controlSurface()
    }
}

public extension ControlCard where Accessory == EmptyView {
    init(_ title: LocalizedStringResource? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, accessory: { EmptyView() }, content: content)
    }
}

public struct ControlTile<MenuContent: View>: View {
    private let title: LocalizedStringResource
    private let status: LocalizedStringResource
    private let symbolName: String
    private let isOn: Bool
    private let action: () -> Void
    private let menu: MenuContent

    public init(
        _ title: LocalizedStringResource,
        status: LocalizedStringResource,
        symbolName: String,
        isOn: Bool,
        action: @escaping () -> Void,
        @ViewBuilder menu: () -> MenuContent
    ) {
        self.title = title
        self.status = status
        self.symbolName = symbolName
        self.isOn = isOn
        self.action = action
        self.menu = menu()
    }

    public var body: some View {
        HStack(spacing: 8) {
            Button(action: action) {
                HStack(spacing: 8) {
                    Image(systemName: symbolName)
                        .foregroundStyle(isOn ? Color.white : Color.primary)
                        .frame(width: 28, height: 28)
                        .background(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary), in: .circle)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title)
                            .font(.callout.weight(.semibold))
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isOn ? .isSelected : [])

            if MenuContent.self != EmptyView.self {
                Menu {
                    menu
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(Text("\(String(localized: title)) options"))
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
                .fixedSize()
            }
        }
        .controlSurface()
    }
}

public extension ControlTile where MenuContent == EmptyView {
    init(_ title: LocalizedStringResource, status: LocalizedStringResource, symbolName: String, isOn: Bool, action: @escaping () -> Void) {
        self.init(title, status: status, symbolName: symbolName, isOn: isOn, action: action, menu: { EmptyView() })
    }
}

public struct ControlSlider: View {
    private let label: LocalizedStringResource
    private let caption: String?
    private let symbolName: String
    @Binding private var value: Double
    private let onEditingChanged: (Bool) -> Void

    /// `label` is what VoiceOver reads; `caption` also shows on screen, to tell apart
    /// several sliders with the same symbol.
    public init(
        _ label: LocalizedStringResource,
        caption: String? = nil,
        symbolName: String,
        value: Binding<Double>,
        onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        self.label = label
        self.caption = caption
        self.symbolName = symbolName
        self._value = value
        self.onEditingChanged = onEditingChanged
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let caption {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityHidden(true)
            }
            HStack(spacing: 8) {
                Image(systemName: symbolName)
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Slider(value: $value, onEditingChanged: onEditingChanged)
                    .controlSize(.small)
                    .accessibilityLabel(Text(label))
            }
        }
    }
}

public struct ControlAppSlider: View {
    private let appName: String
    private let icon: NSImage
    @Binding private var value: Double

    public init(_ appName: String, icon: NSImage, value: Binding<Double>) {
        self.appName = appName
        self.icon = icon
        self._value = value
    }

    public var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 18, height: 18)
                .accessibilityHidden(true)
            Slider(value: $value)
                .controlSize(.small)
                .accessibilityLabel(Text(appName))
                .help(Text(appName))
        }
    }
}

public struct ControlActionButton: View {
    private let title: LocalizedStringResource
    private let symbolName: String
    private let action: () -> Void

    public init(_ title: LocalizedStringResource, symbolName: String, action: @escaping () -> Void) {
        self.title = title
        self.symbolName = symbolName
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbolName)
                    .imageScale(.large)
                    .frame(height: 22)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
