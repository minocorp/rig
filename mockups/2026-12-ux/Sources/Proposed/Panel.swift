import SwiftUI

struct PanelMockup: View {
    enum State { case normal, attention, search }
    let state: State

    var body: some View {
        VStack(spacing: 8) {
            searchField
            if state == .search {
                results
            } else {
                if state == .attention { attention }
                actions
                toggles
                sound
                system
                footer
            }
        }
        .padding(10)
        .frame(width: 340)
        .mockPanel()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 20)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            if state == .search {
                Text("녹화")
            } else {
                Text("기능이나 설정 찾기").foregroundStyle(.secondary)
            }
            Spacer()
            Text("⌃⌥R").font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(Color.primary.opacity(0.06), in: .capsule)
    }

    private var attention: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text("화면 캡처가 멈춰 있습니다").font(.callout.weight(.semibold))
                Text("화면 기록 권한이 필요합니다").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("허용…") {}.controlSize(.small)
        }
        .tile()
    }

    private func action(_ title: String, _ symbol: String, dimmed: Bool = false) -> some View {
        VStack(spacing: 5) {
            Image(systemName: symbol).font(.title3).frame(height: 22)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .opacity(dimmed ? 0.4 : 1)
    }

    private var actions: some View {
        let off = state == .attention
        return HStack(spacing: 0) {
            action("영역 캡처", "crop", dimmed: off)
            action("녹화", "record.circle", dimmed: off)
            action("글자 복사", "text.viewfinder", dimmed: off)
            action("색 추출", "eyedropper", dimmed: off)
            action("클립보드", "doc.on.clipboard")
        }
        .tile()
    }

    private func toggle(_ title: String, _ status: String, _ symbol: String, on: Bool, menu: Bool = false) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(on ? Color.white : Color.primary)
                .frame(width: 28, height: 28)
                .background(on ? Color.accentColor : Color.primary.opacity(0.1), in: .circle)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.callout.weight(.semibold))
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if menu { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
        }
        .tile()
    }

    private var toggles: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                toggle("잠자기 방지", "48분 남음", "cup.and.saucer.fill", on: true, menu: true)
                toggle("마이크 음소거", "꺼짐", "mic.slash", on: false)
            }
            GridRow {
                toggle("아이콘 숨기기", "9개 숨김", "menubar.rectangle", on: true, menu: true)
                toggle("바탕화면 비우기", "꺼짐", "menubar.dock.rectangle", on: false)
            }
        }
    }

    private var sound: some View {
        VStack(alignment: .leading, spacing: 8) {
            slider("speaker.wave.2.fill", "소리", 0.62)
            slider("music.note", "음악", 0.45)
            slider("safari", "Safari", 0.8)
        }
        .tile()
    }

    private func slider(_ symbol: String, _ title: String, _ value: Double) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
            Text(title).font(.callout).frame(width: 44, alignment: .leading)
            Slider(value: .constant(value)).controlSize(.small)
            Text(value, format: .percent.precision(.fractionLength(0)))
                .font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(width: 32, alignment: .trailing)
        }
    }

    private var system: some View {
        HStack(spacing: 0) {
            metric("CPU", "18%"); metric("메모리", "64%"); metric("온도", "52°"); metric("받기", "1.2 MB/s")
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        }
        .tile()
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout.weight(.semibold)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footer: some View {
        HStack {
            Text("편집")
            Spacer()
            Image(systemName: "gearshape")
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 2) {
            header("실행")
            result("영역 녹화", "화면 캡처", "record.circle", "⌃⌥⇧V", selected: true)
            header("설정")
            result("녹화 형식", "화면 캡처 · MP4", "gearshape", nil)
            result("시스템 소리 녹음", "화면 캡처 · 꺼짐", "gearshape", nil)
            result("화면 기록 권한", "허용됨", "hand.raised", nil)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func header(_ title: String) -> some View {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.top, 6)
    }

    private func result(_ title: String, _ detail: String, _ symbol: String, _ keys: String?, selected: Bool = false) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 20)
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(selected ? Color.white.opacity(0.85) : Color.secondary)
            }
            Spacer()
            if let keys { Text(keys).font(.callout) }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .foregroundStyle(selected ? Color.white : Color.primary)
        .background(selected ? Color.accentColor : Color.clear, in: .rect(cornerRadius: 10, style: .continuous))
    }
}

/// Failures stay until read and offer the fix. Successes keep the short HUD.
struct ToastMockup: View {
    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("캡처하지 못했습니다").font(.headline)
                    Text("화면 기록 권한이 꺼져 있습니다.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("권한 열기…") {}
                Image(systemName: "xmark").foregroundStyle(.secondary)
            }
            .padding(14).frame(width: 410).mockPanel(16)
            HStack(spacing: 12) {
                Image(systemName: "trash").font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Figma를 제거했습니다").font(.headline)
                    Text("관련 파일 14개, 2.1GB를 휴지통으로 옮겼습니다.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("되돌리기") {}
            }
            .padding(14).frame(width: 410).mockPanel(16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Shown while ⌃⌥ is held for 0.6 s.
struct GuideMockup: View {
    var body: some View {
        VStack(spacing: 16) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 5), spacing: 16) {
                ForEach(Snap.main) { snap in
                    VStack(spacing: 6) {
                        SnapGlyph(area: snap.area, width: 72)
                        HStack(spacing: 5) {
                            Text(snap.keys.replacingOccurrences(of: "⌃⌥", with: "")).fontWeight(.semibold)
                            Text(snap.id).foregroundStyle(.secondary)
                        }
                        .font(.callout)
                    }
                }
            }
            Divider()
            HStack(spacing: 18) {
                hint("V", "클립보드"); hint("P", "서식 없이 붙여넣기"); hint("B", "메뉴 막대 아이콘"); hint("⇧", "캡처와 도구 더 보기")
            }
            .font(.callout)
        }
        .padding(20).frame(width: 700).mockPanel()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private func hint(_ key: String, _ title: String) -> some View {
        HStack(spacing: 5) { Text(key).fontWeight(.semibold); Text(title).foregroundStyle(.secondary) }
    }
}
