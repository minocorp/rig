import SwiftUI

public extension View {
    func controlSurface() -> some View {
        padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 14, style: .continuous))
    }
}

public struct ControlCard<Accessory: View, Content: View>: View {
    private let title: String?
    private let accessory: Accessory
    private let content: Content

    public init(_ title: String? = nil, @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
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
    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, accessory: { EmptyView() }, content: content)
    }
}

public struct ControlTile<MenuContent: View>: View {
    private let title: String
    private let status: String
    private let symbolName: String
    private let isOn: Bool
    private let action: () -> Void
    private let menu: MenuContent

    public init(
        _ title: String,
        status: String,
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

            if MenuContent.self != EmptyView.self {
                Menu {
                    menu
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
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
    init(_ title: String, status: String, symbolName: String, isOn: Bool, action: @escaping () -> Void) {
        self.init(title, status: status, symbolName: symbolName, isOn: isOn, action: action, menu: { EmptyView() })
    }
}

public struct ControlSlider: View {
    private let symbolName: String
    @Binding private var value: Double
    private let onEditingChanged: (Bool) -> Void

    public init(symbolName: String, value: Binding<Double>, onEditingChanged: @escaping (Bool) -> Void = { _ in }) {
        self.symbolName = symbolName
        self._value = value
        self.onEditingChanged = onEditingChanged
    }

    public var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbolName)
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Slider(value: $value, onEditingChanged: onEditingChanged)
                .controlSize(.small)
        }
    }
}

public struct ControlAppSlider: View {
    private let icon: NSImage
    @Binding private var value: Double

    public init(icon: NSImage, value: Binding<Double>) {
        self.icon = icon
        self._value = value
    }

    public var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 18, height: 18)
            Slider(value: $value)
                .controlSize(.small)
        }
    }
}

public struct ControlActionButton: View {
    private let title: String
    private let symbolName: String
    private let action: () -> Void

    public init(_ title: String, symbolName: String, action: @escaping () -> Void) {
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
