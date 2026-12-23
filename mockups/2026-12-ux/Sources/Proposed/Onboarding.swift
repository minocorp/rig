import SwiftUI

private struct Step<Content: View>: View {
    let title: String
    let message: String
    let index: Int
    let next: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Text(title).font(.title.bold())
                Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(.top, 44).padding(.horizontal, 40)
            content.frame(maxHeight: .infinity, alignment: .top)
            HStack {
                if index > 0 { Button("뒤로") {} } else { Button("설정 가져오기…") {} }
                Spacer()
                Text("\(index + 1)/3").foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button(next) {}.buttonStyle(.borderedProminent)
            }
            .padding(20)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct OnboardingChoose: View {
    private let jobs: [(String, String, String, Bool)] = [
        ("rectangle.split.2x1", "창을 빠르게 정리하고 전환", "창 배치, 창 전환", true),
        ("doc.on.clipboard", "복사한 것을 다시 찾기", "클립보드", true),
        ("camera.viewfinder", "화면을 캡처하고 녹화", "화면 캡처", true),
        ("speaker.wave.2", "소리와 외장 모니터 조절", "소리, 디스플레이", false),
        ("menubar.rectangle", "메뉴 막대를 깔끔하게", "메뉴 막대, 시스템 모니터", false),
        ("keyboard", "마우스, 키보드, Finder 길들이기", "키보드와 마우스, Finder와 앱", false),
    ]
    var body: some View {
        Step(title: "무엇을 하고 싶으세요?", message: "고른 도구만 켭니다. 나머지는 나중에 켤 수 있습니다.", index: 0, next: "계속") {
            Form {
                Section {
                    ForEach(jobs, id: \.1) { job in
                        Toggle(isOn: .constant(job.3)) {
                            Label {
                                Text(job.1)
                                Text(job.2)
                            } icon: {
                                Image(systemName: job.0).frame(width: 26)
                            }
                        }
                        .toggleStyle(.switch)
                    }
                }
            }
            .formStyle(.grouped)
        }
    }
}

struct OnboardingPermissions: View {
    var body: some View {
        Step(title: "권한 두 가지가 필요합니다", message: "고른 도구에 필요한 것만 요청합니다. 허용하면 바로 확인됩니다.", index: 1, next: "계속") {
            Form {
                Section {
                    LabeledContent {
                        Label("허용됨", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } label: {
                        Label { Text("손쉬운 사용"); Text("창을 옮기고, 고른 항목을 붙여넣습니다.") } icon: { Image(systemName: "accessibility").frame(width: 26) }
                    }
                    LabeledContent {
                        Button("허용…") {}
                    } label: {
                        Label { Text("화면 기록"); Text("화면을 캡처하고 녹화합니다.") } icon: { Image(systemName: "rectangle.dashed.badge.record").frame(width: 26) }
                    }
                } footer: {
                    Text("허용하지 않아도 계속할 수 있습니다. 그 도구는 권한을 줄 때까지 쉬고, 메뉴 막대 패널에 표시됩니다.")
                }
            }
            .formStyle(.grouped)
        }
    }
}

struct OnboardingTry: View {
    var body: some View {
        Step(title: "한번 해보세요", message: "이 창을 그대로 두고 단축키를 눌러 보세요.", index: 2, next: "시작하기") {
            Form {
                Section {
                    row("창을 왼쪽 절반으로", "⌃⌥←", done: true)
                    row("복사한 기록 열기", "⌃⌥V", done: true)
                    row("Rig 열기", "⌃⌥R", done: false)
                } footer: {
                    Text("단축키가 기억나지 않으면 ⌃⌥를 누르고 계세요.")
                }
                Section {
                    Toggle("로그인할 때 Rig 열기", isOn: .constant(true)).toggleStyle(.switch).controlSize(.mini)
                }
            }
            .formStyle(.grouped)
        }
    }
    private func row(_ title: String, _ keys: String, done: Bool) -> some View {
        HStack {
            Image(systemName: done ? "checkmark.circle.fill" : "circle").foregroundStyle(done ? Color.green : Color.secondary)
            Text(title)
            Spacer()
            Keys(keys)
        }
    }
}
