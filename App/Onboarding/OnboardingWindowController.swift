import AppKit
import SwiftUI
import UniformTypeIdentifiers
import CoreKit
import CoreUI

@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private let host: ModuleHost
    private let onComplete: () -> Void
    private var window: NSWindow?

    init(host: ModuleHost, onComplete: @escaping () -> Void) {
        self.host = host
        self.onComplete = onComplete
    }

    func show() {
        // The buttons are at the bottom, so the window must fit above the Dock on small screens.
        let available = (NSScreen.main?.visibleFrame.height ?? 720) - 40
        let size = NSSize(width: 500, height: min(640, available))
        let view = OnboardingView(host: host) { [weak self] in self?.window?.close() }
            .frame(width: size.width, height: size.height)
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = String(localized: "Welcome to Rig")
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(size)
        window.center()
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        // macOS may refuse to activate an app that opened by itself.
        window.orderFrontRegardless()
    }

    /// Closing the first page leaves onboarding for the next launch. After that the choice
    /// is saved, so closing the window is the same as finishing.
    func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
        window = nil
        if host.configStore.config.hasCompletedOnboarding {
            onComplete()
        }
    }
}

private struct OnboardingView: View {
    let host: ModuleHost
    let onFinish: () -> Void

    @State private var hasChosenTools = false

    var body: some View {
        Group {
            if hasChosenTools {
                OnboardingAccessibilityPage(host: host, tools: toolsNeedingAccessibility, onFinish: onFinish)
            } else {
                OnboardingToolsPage(host: host) {
                    if toolsNeedingAccessibility.isEmpty || host.permissionCenter.accessibilityGranted {
                        onFinish()
                    } else {
                        hasChosenTools = true
                    }
                }
            }
        }
    }

    private var toolsNeedingAccessibility: [any UtilityModule] {
        host.modules.filter {
            host.configStore.isModuleEnabled($0.id) && $0.requiredPermissions.contains(.accessibility)
        }
    }
}

private struct OnboardingToolsPage: View {
    let host: ModuleHost
    let onContinue: () -> Void

    @State private var selection: Set<String> = [
        RigModuleID.windowManager,
        RigModuleID.windowSwitcher,
        RigModuleID.clipboard,
        RigModuleID.audioControl,
        RigModuleID.keepAwake,
        RigModuleID.menuBar
    ]
    @State private var importError: String?

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Text("Welcome to Rig")
                    .font(.largeTitle.bold())
                Text("Choose the tools you want. You can change this anytime in Settings.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.top, 36)
            .padding(.horizontal, 32)

            Form {
                Section {
                    ForEach(host.modules, id: \.id) { module in
                        Toggle(isOn: Binding(
                            get: { selection.contains(module.id) },
                            set: { if $0 { selection.insert(module.id) } else { selection.remove(module.id) } }
                        )) {
                            Label {
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(module.name)
                                        Text(module.summary)
                                            .font(.callout)
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer()
                                    if let shortcut = mainShortcut(of: module) {
                                        Text(shortcut.displayString)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            } icon: {
                                Image(systemName: module.symbolName)
                                    .frame(width: 22)
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                Button("Import Settings…", action: importConfig)
                Spacer()
                Button("Continue", action: finish)
                    .keyboardShortcut(.defaultAction)
                    .disabled(selection.isEmpty)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .alert("Couldn’t Import Settings", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importError ?? "")
        }
    }

    /// The first action listed is the one the module is mostly used for.
    private func mainShortcut(of module: any UtilityModule) -> HotkeySpec? {
        module.hotkeyDescriptors.lazy.compactMap { module.defaultHotkeys[$0.id] }.first
    }

    private func importConfig() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try host.configStore.importConfig(from: url)
            complete()
        } catch {
            importError = error.localizedDescription
        }
    }

    private func finish() {
        for module in host.modules {
            host.configStore.setModuleEnabled(module.id, enabled: selection.contains(module.id))
        }
        complete()
    }

    private func complete() {
        host.configStore.setOnboardingCompleted(true)
        host.configStore.flushNow()
        Task {
            await host.reconcileAll()
            onContinue()
        }
    }
}

/// Asks for the one permission most tools share, after saying which of them need it and
/// before macOS shows its own prompt. The others are asked for when a tool first needs them.
private struct OnboardingAccessibilityPage: View {
    let host: ModuleHost
    let tools: [any UtilityModule]
    let onFinish: () -> Void

    var body: some View {
        let granted = host.permissionCenter.accessibilityGranted
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                Image(systemName: granted ? "checkmark.circle.fill" : "hand.raised.fill")
                    .font(.largeTitle)
                    .imageScale(.large)
                    .foregroundStyle(granted ? AnyShapeStyle(.green) : AnyShapeStyle(.tint))
                    .accessibilityHidden(true)
                Text(granted ? "Rig Is Ready" : "Allow Accessibility")
                    .font(.largeTitle.bold())
                Text(granted
                    ? "Click the Rig icon in the menu bar to use your tools. Right-click it to see every shortcut."
                    : "These tools move windows or respond to keys, so macOS needs your permission. They stay off until you allow it.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 56)
            .padding(.horizontal, 40)

            Form {
                Section {
                    ForEach(tools, id: \.id) { module in
                        Label {
                            Text(module.name)
                        } icon: {
                            Image(systemName: module.symbolName)
                                .frame(width: 22)
                        }
                    }
                } footer: {
                    if host.permissionCenter.accessibilityLimitedToSomeApps {
                        Text("Rig is allowed to control only some apps. Choose all apps.")
                    } else if !granted {
                        Text("In System Settings, turn on Rig in the Accessibility list.")
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                if !granted {
                    Button("Not Now", action: onFinish)
                }
                Spacer()
                if granted {
                    Button("Done", action: onFinish)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Open System Settings…") {
                        host.permissionCenter.request(.accessibility)
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .onAppear { host.permissionCenter.beginActivePolling() }
        .onDisappear { host.permissionCenter.endActivePolling() }
    }
}
