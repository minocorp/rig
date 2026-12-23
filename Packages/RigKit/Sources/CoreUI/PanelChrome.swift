import SwiftUI

public enum PanelShape {
    public static let cornerRadius: CGFloat = 20
}

public extension View {
    func panelSurface() -> some View {
        glassEffect(.regular, in: .rect(cornerRadius: PanelShape.cornerRadius, style: .continuous))
    }
}

public struct KeyHint: Hashable, Sendable {
    public let key: String
    public let title: String

    public init(_ key: String, _ title: LocalizedStringResource) {
        self.key = key
        self.title = String(localized: title)
    }
}

public struct KeyHintBar: View {
    private let hints: [KeyHint]

    public init(_ hints: [KeyHint]) {
        self.hints = hints
    }

    public var body: some View {
        HStack(spacing: 14) {
            ForEach(hints, id: \.self) { hint in
                HStack(spacing: 4) {
                    Text(hint.key)
                        .fontWeight(.semibold)
                    Text(hint.title)
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}
