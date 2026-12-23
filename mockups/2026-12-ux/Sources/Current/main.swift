import AppKit
import SwiftUI
import CoreKit
import CoreUI
import Modules

// Renders today's screens from the app's own view files. It never boots the host, so no
// module starts, no event tap or shortcut is registered and no login item changes.
// render.sh points CFFIXED_USER_HOME at a sample folder so the user's settings stay untouched.
precondition(ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil, "run through render.sh")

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

/// Control Center with every pinned module, laid out like ControlCenterView but without the
/// "is running" check, since nothing runs here.
struct IdleControlCenter: View {
    let host: ModuleHost
    var body: some View {
        VStack(spacing: 8) {
            let items = host.configStore.config.pinnedControlCenterModules.compactMap { host.module(id: $0) }.flatMap { $0.makeControls(host.context) }
            let halves = items.filter { $0.width == .half }
            ForEach(items.filter { $0.width == .full }) { $0.view }
            LazyVGrid(columns: [GridItem(spacing: 8), GridItem()], spacing: 8) { ForEach(halves) { $0.view } }
        }
        .padding(10).frame(width: 340).fixedSize(horizontal: false, vertical: true).panelSurface()
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.appearance = NSAppearance(named: argument("--appearance") == "dark" ? .darkAqua : .aqua)

let host = ModuleHost(modules: RigModules.all())
let navigator = SettingsNavigator()
let screen = argument("--screen") ?? "modules"

@MainActor func content() -> AnyView {
    switch screen {
    case "general": return AnyView(GeneralPane(host: host, updater: SparkleUpdater()))
    case "shortcuts": return AnyView(ShortcutsPane(host: host))
    case "permissions": return AnyView(PermissionsPane(host: host))
    case "controlcenter": return AnyView(IdleControlCenter(host: host).padding(24))
    default:
        navigator.selectedModuleID = argument("--module") ?? "windowManager"
        return AnyView(ModulesPane(host: host, navigator: navigator))
    }
}

Task { @MainActor in
    await host.configStore.load()
    let window: NSWindow
    if screen == "onboarding" {
        let controller = OnboardingWindowController(host: host) {}
        controller.show()
        window = NSApp.windows.first { $0.title == "Welcome to Rig" }!
    } else {
        window = NSWindow(contentViewController: NSHostingController(rootView: content()))
        window.styleMask = [.titled, .closable]
        window.title = screen
    }
    window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
    window.orderFront(nil)
    try? await Task.sleep(for: .seconds(1.5))
    if let path = argument("--snapshot") { snapshot(window, to: path) }
    exit(0)
}
app.run()
