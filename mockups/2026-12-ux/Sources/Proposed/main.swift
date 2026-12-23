import AppKit
import SwiftUI

// Mockups for docs/design/2026-12-ux.
//   swift run Proposed --screen panel                       live window
//   swift run Proposed --screen panel --snapshot out.png    2x PNG, nothing on screen
// Offscreen drawing has no Liquid Glass, so floating panels use a plain fill here. The app
// keeps CoreUI's panelSurface().

struct Screen {
    let name: String
    let size: NSSize
    var chrome = true
    let view: @MainActor () -> AnyView
}

let screens: [Screen] = [
    Screen(name: "panel", size: NSSize(width: 380, height: 470), chrome: false) { AnyView(PanelMockup(state: .normal)) },
    Screen(name: "panel-attention", size: NSSize(width: 380, height: 520), chrome: false) { AnyView(PanelMockup(state: .attention)) },
    Screen(name: "panel-search", size: NSSize(width: 380, height: 330), chrome: false) { AnyView(PanelMockup(state: .search)) },
    Screen(name: "settings-windows", size: NSSize(width: 860, height: 660)) { AnyView(SettingsMockup(page: .windows)) },
    Screen(name: "settings-search", size: NSSize(width: 860, height: 660)) { AnyView(SettingsMockup(page: .search)) },
    Screen(name: "settings-shortcuts", size: NSSize(width: 860, height: 660)) { AnyView(SettingsMockup(page: .shortcuts)) },
    Screen(name: "onboarding-1-choose", size: NSSize(width: 560, height: 600)) { AnyView(OnboardingChoose()) },
    Screen(name: "onboarding-2-permissions", size: NSSize(width: 560, height: 600)) { AnyView(OnboardingPermissions()) },
    Screen(name: "onboarding-3-try", size: NSSize(width: 560, height: 600)) { AnyView(OnboardingTry()) },
    Screen(name: "guide", size: NSSize(width: 760, height: 430), chrome: false) { AnyView(GuideMockup()) },
    Screen(name: "toast", size: NSSize(width: 460, height: 230), chrome: false) { AnyView(ToastMockup()) },
]

func argument(_ name: String) -> String? {
    let args = CommandLine.arguments
    return args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
}

@MainActor func snapshot(_ window: NSWindow, to path: String) {
    guard let view = window.contentView?.superview ?? window.contentView,
          let rep = NSBitmapImageRep(
              bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2),
              pixelsHigh: Int(view.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
              hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    else { return }
    rep.size = view.bounds.size
    view.cacheDisplay(in: view.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
}

if CommandLine.arguments.contains("--list") {
    print(screens.map(\.name).joined(separator: "\n"))
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(argument("--snapshot") == nil ? .regular : .accessory)
app.appearance = NSAppearance(named: argument("--appearance") == "dark" ? .darkAqua : .aqua)
let screen = screens.first { $0.name == argument("--screen") } ?? screens[0]
let window = NSWindow(
    contentRect: NSRect(origin: .zero, size: screen.size),
    styleMask: screen.chrome ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView] : [.borderless],
    backing: .buffered, defer: false)
window.title = "Rig"
window.titlebarAppearsTransparent = true
window.titleVisibility = .hidden
window.contentView = NSHostingView(rootView: screen.view()
    .environment(\.locale, Locale(identifier: "ko"))
    .environment(\.controlActiveState, .active)
    .frame(width: screen.size.width, height: screen.size.height))
if let path = argument("--snapshot") {
    window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
    window.orderFront(nil)
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
        snapshot(window, to: path)
        exit(0)
    }
} else {
    window.center()
    window.makeKeyAndOrderFront(nil)
    app.activate()
}
app.run()
