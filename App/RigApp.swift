import AppKit
import SwiftUI
import CoreKit
import Modules

@MainActor
final class RigAppDelegate: NSObject, NSApplicationDelegate {
    private var host: ModuleHost!
    private var updater: SparkleUpdater!
    private var statusBarController: StatusBarController!
    private var settingsController: SettingsWindowController!
    private var onboardingController: OnboardingWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        updater = SparkleUpdater()
        host = ModuleHost(modules: RigModules.all())
        settingsController = SettingsWindowController(host: host, updater: updater)
        statusBarController = StatusBarController(host: host) { [weak self] in
            self?.settingsController.show()
        }

        Task { [weak self] in
            guard let self else { return }
            await self.host.boot()
            if !self.host.configStore.config.hasCompletedOnboarding {
                let onboarding = OnboardingWindowController(host: self.host) { [weak self] in
                    self?.onboardingController = nil
                    self?.settingsController.show()
                }
                self.onboardingController = onboarding
                onboarding.show()
            }
        }
    }

    /// Escape hatch: reopening Rig from Spotlight or Finder always surfaces Settings
    /// even if the menu bar icon was hidden behind the notch or a divider.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settingsController?.show()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        let h = host
        let semaphore = DispatchSemaphore(value: 0)
        Task { @MainActor in
            await h?.shutdown()
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 1.0)
    }
}

@main
struct RigApp: App {
    @NSApplicationDelegateAdaptor(RigAppDelegate.self) private var delegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}
