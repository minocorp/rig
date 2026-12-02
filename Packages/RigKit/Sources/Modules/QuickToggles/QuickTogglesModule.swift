import AppKit
import SwiftUI
import Observation
import CoreKit
import CoreUI
import PlatformCBridge

@MainActor
@Observable
public final class QuickTogglesState {
    public var desktopIconsHidden: Bool = false
    public var hiddenFilesVisible: Bool = false
    public var darkModeEnabled: Bool = false
    public var keyboardLocked: Bool = false
}

@MainActor
public final class QuickTogglesModule: UtilityModule {
    public let id = RigModuleID.quickToggles
    public let name = "System Toggles"
    public let summary = "Hide desktop icons, show hidden files, switch Dark Mode, and lock keyboard"
    public let requiredPermissions: Set<SystemPermission> = []

    public let state = QuickTogglesState()

    private var lockTimer: Timer?
    private weak var moduleContext: ModuleContext?

    public init() {}

    public func start(context: ModuleContext) async throws {
        moduleContext = context
        refreshOSState()
    }

    public func stop() async {
        setKeyboardLocked(false)
    }

    public func refreshOSState() {
        let finderDefaults = UserDefaults(suiteName: "com.apple.finder")
        let createDesktop = finderDefaults?.object(forKey: "CreateDesktop") as? Bool ?? true
        state.desktopIconsHidden = !createDesktop
        state.hiddenFilesVisible = finderDefaults?.bool(forKey: "AppleShowAllFiles") ?? false
        state.darkModeEnabled = RigIsDarkMode()
    }

    public func setDesktopIconsHidden(_ hidden: Bool) {
        state.desktopIconsHidden = hidden
        runDefaultsAndRestartFinder(key: "CreateDesktop", value: hidden ? "false" : "true")
    }

    public func setHiddenFilesVisible(_ visible: Bool) {
        state.hiddenFilesVisible = visible
        runDefaultsAndRestartFinder(key: "AppleShowAllFiles", value: visible ? "true" : "false")
    }

    public func setDarkMode(_ dark: Bool) {
        state.darkModeEnabled = dark
        _ = RigSetDarkMode(dark)
    }

    public func setKeyboardLocked(_ locked: Bool) {
        lockTimer?.invalidate()
        lockTimer = nil
        state.keyboardLocked = locked

        guard let context = moduleContext else { return }
        if locked && context.permissionCenter.hasFullAccessibility {
            context.scopedTap.setKeyHandler(id: "quickToggles.keyboardLock") { [weak self] _, keyCode, _ in
                if keyCode == 53 { // Escape unlocks
                    Task { @MainActor [weak self] in
                        self?.setKeyboardLocked(false)
                    }
                }
                return .swallow
            }
            lockTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.setKeyboardLocked(false)
                }
            }
        } else {
            context.scopedTap.setKeyHandler(id: "quickToggles.keyboardLock", handler: nil)
            if locked {
                state.keyboardLocked = false
            }
        }
    }

    private func runDefaultsAndRestartFinder(key: String, value: String) {
        DispatchQueue.global(qos: .utility).async {
            let defaultsTask = Process()
            defaultsTask.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
            defaultsTask.arguments = ["write", "com.apple.finder", key, "-bool", value]
            try? defaultsTask.run()
            defaultsTask.waitUntilExit()

            let killTask = Process()
            killTask.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            killTask.arguments = ["Finder"]
            try? killTask.run()
            killTask.waitUntilExit()
        }
    }

    public func makeSettingsView(context: ModuleContext) -> AnyView {
        AnyView(QuickTogglesView(module: self, state: state, hasAccessibility: context.permissionCenter.hasFullAccessibility))
    }

    public func makeControlCenterSection(context: ModuleContext) -> AnyView? {
        AnyView(QuickTogglesView(module: self, state: state, hasAccessibility: context.permissionCenter.hasFullAccessibility))
    }
}

private struct QuickTogglesView: View {
    let module: QuickTogglesModule
    let state: QuickTogglesState
    let hasAccessibility: Bool

    var body: some View {
        GroupedSection {
            SettingsRow("Hide Desktop Icons") {
                Toggle("", isOn: Binding(
                    get: { state.desktopIconsHidden },
                    set: { module.setDesktopIconsHidden($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }
            InsetDivider()
            SettingsRow("Show Hidden Files in Finder") {
                Toggle("", isOn: Binding(
                    get: { state.hiddenFilesVisible },
                    set: { module.setHiddenFilesVisible($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }
            InsetDivider()
            SettingsRow("Dark Mode") {
                Toggle("", isOn: Binding(
                    get: { state.darkModeEnabled },
                    set: { module.setDarkMode($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }
            if hasAccessibility {
                InsetDivider()
                SettingsRow("Clean Keyboard Lock", subtitle: "Ignores keys for 30s. Press Esc to unlock.") {
                    Toggle("", isOn: Binding(
                        get: { state.keyboardLocked },
                        set: { module.setKeyboardLocked($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }
        }
    }
}
