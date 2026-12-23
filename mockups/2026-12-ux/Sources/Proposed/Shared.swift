import SwiftUI

struct Tool: Identifiable {
    let id: String
    let symbol: String
    var isOn = true
    var needsPermission = false
}

struct ToolGroup: Identifiable {
    let id: String
    let tools: [Tool]
}

enum Sample {
    static let groups: [ToolGroup] = [
        ToolGroup(id: "창", tools: [
            Tool(id: "창 배치", symbol: "rectangle.split.2x1"),
            Tool(id: "창 전환", symbol: "macwindow.on.rectangle"),
        ]),
        ToolGroup(id: "캡처와 복사", tools: [
            Tool(id: "화면 캡처", symbol: "camera.viewfinder", needsPermission: true),
            Tool(id: "클립보드", symbol: "doc.on.clipboard"),
        ]),
        ToolGroup(id: "소리와 화면", tools: [
            Tool(id: "소리", symbol: "speaker.wave.2"),
            Tool(id: "디스플레이", symbol: "display", isOn: false),
        ]),
        ToolGroup(id: "Mac", tools: [
            Tool(id: "잠자기 방지", symbol: "cup.and.saucer"),
            Tool(id: "메뉴 막대", symbol: "menubar.rectangle"),
            Tool(id: "시스템 모니터", symbol: "gauge.with.dots.needle.33percent"),
            Tool(id: "키보드와 마우스", symbol: "keyboard", isOn: false),
            Tool(id: "Finder와 앱", symbol: "macwindow.and.cursorarrow", isOn: false),
            Tool(id: "앱 제거", symbol: "trash", isOn: false),
        ]),
    ]
}

extension View {
    /// Stand-in for CoreUI's panelSurface(), which draws nothing offscreen.
    func mockPanel(_ radius: CGFloat = 20) -> some View {
        background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.separator))
            .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
    }

    func tile() -> some View {
        padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 14, style: .continuous))
    }
}

struct Keys: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.callout.weight(.medium))
            .monospacedDigit()
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.primary.opacity(0.08), in: .rect(cornerRadius: 6, style: .continuous))
    }
}

/// A small screen with the target area filled: says what a shortcut does without words.
struct SnapGlyph: View {
    let area: CGRect
    var width: CGFloat = 54
    var body: some View {
        let height = width * 0.62
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.07))
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Color.accentColor)
                .frame(width: area.width * width - 4, height: area.height * height - 4)
                .offset(x: area.minX * width + 2, y: area.minY * height + 2)
        }
        .frame(width: width, height: height)
    }
}

struct Snap: Identifiable {
    let id: String
    let keys: String
    let area: CGRect
    static func a(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }
    static let main: [Snap] = [
        Snap(id: "왼쪽 절반", keys: "⌃⌥←", area: a(0, 0, 0.5, 1)),
        Snap(id: "오른쪽 절반", keys: "⌃⌥→", area: a(0.5, 0, 0.5, 1)),
        Snap(id: "위쪽 절반", keys: "⌃⌥↑", area: a(0, 0, 1, 0.5)),
        Snap(id: "아래쪽 절반", keys: "⌃⌥↓", area: a(0, 0.5, 1, 0.5)),
        Snap(id: "화면 채우기", keys: "⌃⌥↩", area: a(0, 0, 1, 1)),
        Snap(id: "왼쪽 위", keys: "⌃⌥U", area: a(0, 0, 0.5, 0.5)),
        Snap(id: "오른쪽 위", keys: "⌃⌥I", area: a(0.5, 0, 0.5, 0.5)),
        Snap(id: "왼쪽 아래", keys: "⌃⌥J", area: a(0, 0.5, 0.5, 0.5)),
        Snap(id: "오른쪽 아래", keys: "⌃⌥K", area: a(0.5, 0.5, 0.5, 0.5)),
        Snap(id: "가운데", keys: "⌃⌥C", area: a(0.2, 0.15, 0.6, 0.7)),
        Snap(id: "왼쪽 1/3", keys: "⌃⌥D", area: a(0, 0, 1 / 3, 1)),
        Snap(id: "가운데 1/3", keys: "⌃⌥F", area: a(1 / 3, 0, 1 / 3, 1)),
        Snap(id: "오른쪽 1/3", keys: "⌃⌥G", area: a(2 / 3, 0, 1 / 3, 1)),
        Snap(id: "왼쪽 2/3", keys: "⌃⌥E", area: a(0, 0, 2 / 3, 1)),
        Snap(id: "오른쪽 2/3", keys: "⌃⌥T", area: a(1 / 3, 0, 2 / 3, 1)),
    ]
}
