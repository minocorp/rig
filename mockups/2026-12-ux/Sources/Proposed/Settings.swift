import SwiftUI

struct SettingsMockup: View {
    enum Page { case windows, search, shortcuts }
    let page: Page

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 220).background(Color.primary.opacity(0.035))
            Divider()
            Group {
                switch page {
                case .windows: WindowsPage()
                case .search: SearchPage()
                case .shortcuts: ShortcutsPage()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var selected: String? {
        switch page { case .windows: "창 배치"; case .search: nil; case .shortcuts: "모든 단축키" }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                Text(page == .search ? "휴지통" : "검색").foregroundStyle(page == .search ? .primary : .secondary)
                Spacer()
            }
            .padding(.horizontal, 8).frame(height: 28)
            .background(Color.primary.opacity(0.07), in: .rect(cornerRadius: 8, style: .continuous))
            .padding(.bottom, 8)
            row(Tool(id: "일반", symbol: "gearshape"))
            row(Tool(id: "모든 단축키", symbol: "command"))
            ForEach(Sample.groups) { group in
                Text(group.id).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 8).padding(.top, 10)
                ForEach(group.tools) { row($0) }
            }
            Spacer()
        }
        .padding(.horizontal, 10).padding(.top, 44)
    }

    private func row(_ tool: Tool) -> some View {
        let isSelected = tool.id == selected
        return HStack(spacing: 8) {
            Image(systemName: tool.symbol).frame(width: 20)
                .foregroundStyle(isSelected ? Color.white : tool.isOn ? Color.accentColor : Color.secondary)
            Text(tool.id).foregroundStyle(isSelected ? Color.white : tool.isOn ? Color.primary : Color.secondary)
            Spacer()
            if tool.needsPermission {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).imageScale(.small)
            } else if !tool.isOn {
                Text("꺼짐").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8).frame(height: 27)
        .background(isSelected ? Color.accentColor : Color.clear, in: .rect(cornerRadius: 7, style: .continuous))
    }
}

private struct WindowsPage: View {
    var body: some View {
        Form {
            Section {
                Toggle(isOn: .constant(true)) {
                    Text("창 배치").font(.headline)
                    Text("단축키로 창을 화면 절반, 1/3, 모서리에 맞춥니다.")
                }
                .toggleStyle(.switch)
            }
            Section {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 14) {
                    ForEach(Snap.main) { snap in
                        VStack(spacing: 5) {
                            SnapGlyph(area: snap.area)
                            Text(snap.id).font(.caption)
                            Keys(snap.keys)
                        }
                    }
                }
                .padding(.vertical, 6)
                LabeledContent("디스플레이 이동, 이전 크기, 1/6 배치") { Button("더 보기…") {} }
            } header: {
                Text("단축키")
            } footer: {
                Text("키를 눌러 바꿉니다. ⌃⌥를 누르고 있으면 이 표가 화면에 나타납니다.")
            }
            Section("동작") {
                Toggle("같은 단축키를 반복하면 크기 바꾸기", isOn: .constant(true)).toggleStyle(.switch).controlSize(.mini)
                LabeledContent("창 간격") { HStack { Slider(value: .constant(0.3)).frame(width: 140); Text("8pt").foregroundStyle(.secondary) } }
                LabeledContent("저장한 배치") { Button("업무, 발표…") {} }
            }
        }
        .formStyle(.grouped)
        .padding(.top, 14)
    }
}

private struct SearchPage: View {
    var body: some View {
        Form {
            Section("Finder와 앱") {
                LabeledContent { Button("비우기…") {} } label: { Text("휴지통 비우기"); Text("동작") }
                Toggle(isOn: .constant(false)) { Text("⌫로 휴지통에 버리기"); Text("도구가 꺼져 있습니다. 켜면 함께 켜집니다.") }
                    .toggleStyle(.switch).controlSize(.mini)
            }
            Section("앱 제거") {
                LabeledContent { Button("열기") {} } label: { Text("앱 제거 열기"); Text("동작 · 단축키 없음") }
                Toggle(isOn: .constant(true)) { Text("앱을 휴지통에 버리면 남은 파일도 정리 제안") }
                    .toggleStyle(.switch).controlSize(.mini)
            }
        }
        .formStyle(.grouped)
        .padding(.top, 14)
    }
}

private struct ShortcutsPage: View {
    var body: some View {
        Form {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("⌃⌥⇧K를 두 기능이 함께 쓰고 있습니다")
                        Text("지금은 창 배치만 동작합니다.").font(.callout).foregroundStyle(.secondary)
                    }
                }
                LabeledContent("아래 가운데 1/6") { HStack { Keys("⌃⌥⇧K"); Button("지우기") {} } }
                LabeledContent("잠자기 방지 켜고 끄기") { HStack { Keys("⌃⌥⇧K"); Button("바꾸기…") {} } }
            } header: { Text("해결할 충돌") }
            Section("자주 쓰는 동작") {
                row("Rig 열기", "⌃⌥R"); row("클립보드 기록", "⌃⌥V"); row("영역 캡처", "⌃⌥⇧4"); row("창 전환", "⌥Tab")
            }
            Section("단축키 없음") {
                LabeledContent("앱 제거 열기") { Button("단축키 추가") {} }
                LabeledContent("외장 디스크 모두 추출") { Button("단축키 추가") {} }
            }
        }
        .formStyle(.grouped)
        .padding(.top, 14)
    }
    private func row(_ title: String, _ keys: String) -> some View { LabeledContent(title) { Keys(keys) } }
}
