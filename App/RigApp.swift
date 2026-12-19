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
    private var isShuttingDown = false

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
            // A config that could not be read is not a first launch: show the banner, not onboarding.
            if !self.host.configStore.config.hasCompletedOnboarding, self.host.configStore.loadIssue == nil {
                let onboarding = OnboardingWindowController(host: self.host) { [weak self] in
                    self?.onboardingController = nil
                    self?.settingsController.show(.modules)
                }
                self.onboardingController = onboarding
                onboarding.show()
            } else if self.host.configStore.loadIssue != nil {
                self.settingsController.show()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settingsController?.show()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isShuttingDown else { return .terminateNow }
        isShuttingDown = true
        statusBarController?.hideControlCenter()
        Task { @MainActor [weak self] in
            await self?.host.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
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
