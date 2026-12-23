import AppKit
import SwiftUI
import CoreKit
import Modules

@MainActor
final class RigAppDelegate: NSObject, NSApplicationDelegate {
    private var host: ModuleHost!
    private var supervisor: SupervisorClient!
    private var recovery: RecoveryCenter!
    private var updater: SparkleUpdater!
    private var statusBarController: StatusBarController!
    private var settingsController: SettingsWindowController!
    private var onboardingController: OnboardingWindowController?
    private var powerOffObserver: NSObjectProtocol?
    #if DEBUG
    private var crashLabTrigger: CrashLabTrigger?
    #endif
    private var isShuttingDown = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Crash-only (design 2026-12-reliability §0): an uncaught Objective-C exception on
        // the main thread ends Rig with a crash report the supervisor can attribute and
        // recover from, instead of AppKit logging it and carrying on in an unknown state.
        UserDefaults.standard.register(defaults: ["NSApplicationCrashOnExceptions": true])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        updater = SparkleUpdater()
        supervisor = SupervisorClient()
        host = ModuleHost(modules: RigModules.all() + RigModules.debugModules(), recovery: supervisor)
        recovery = RecoveryCenter(host: host, supervisor: supervisor)
        settingsController = SettingsWindowController(host: host, updater: updater, recovery: recovery)
        statusBarController = StatusBarController(
            host: host,
            recovery: recovery,
            onOpenSettings: { [weak self] in self?.settingsController.show() },
            onShowRecovery: { [weak self] in self?.settingsController.show(.recovery) }
        )
        powerOffObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification,
            object: nil,
            queue: .main
        ) { _ in
            QuitIntent.set(.logout)
        }

        Task { [weak self] in
            guard let self else { return }
            // Boot says hello to the supervisor before any module starts (§2.2).
            await self.host.boot()
            self.recovery.didBoot()
            #if DEBUG
            let trigger = CrashLabTrigger(host: self.host)
            trigger.start()
            self.crashLabTrigger = trigger
            #endif
            // A config that could not be read is not a first launch: show the banner, not onboarding.
            if !self.host.configStore.config.hasCompletedOnboarding, self.host.configStore.loadIssue == nil {
                let onboarding = OnboardingWindowController(host: self.host) { [weak self] in
                    self?.onboardingController = nil
                    self?.statusBarController.showControlCenter()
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
        let reason = QuitIntent.take()
        statusBarController?.hideControlCenter()
        Task { @MainActor [weak self] in
            // Goodbye first: from here on the exit is deliberate, even if stopping a module
            // goes wrong, so the supervisor must not relaunch (§2.2).
            // Optional chaining: a quit can arrive before launch finished creating these.
            await self?.supervisor?.goodbye(reason)
            await self?.host?.shutdown()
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
