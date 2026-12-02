import AppKit
import SwiftUI
import UniformTypeIdentifiers
import CoreKit
import CoreUI

@MainActor
final class OnboardingWindowController {
    private let host: ModuleHost
    private let onComplete: () -> Void
    private var window: NSWindow?

    init(host: ModuleHost, onComplete: @escaping () -> Void) {
        self.host = host
        self.onComplete = onComplete
    }

    func show() {
        let view = OnboardingView(host: host) { [weak self] in
            self?.window?.close()
            self?.window = nil
            self?.onComplete()
        }
        let hosting = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: hosting)
        win.title = "Set up Rig"
        win.styleMask = [.titled, .closable]
        win.setContentSize(NSSize(width: 460, height: 480))
        win.center()
        win.isReleasedWhenClosed = false
        self.window = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }
}

private struct OnboardingView: View {
    enum Mode { case restore, fresh }

    let host: ModuleHost
    let onFinish: () -> Void

    @State private var mode: Mode = .fresh
    @State private var selectedIDs: Set<String> = [
        RigModuleID.windowManager,
        RigModuleID.systemMonitor,
        RigModuleID.keepAwake
    ]
    @State private var importedCount: Int?
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Set up Rig")
                    .font(.title2.weight(.semibold))
                Text("Restore a config.json from another Mac or pick modules to enable.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Picker("", selection: $mode) {
                Text("Start fresh").tag(Mode.fresh)
                Text("Restore config.json").tag(Mode.restore)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if mode == .restore {
                GroupedSection {
                    SettingsRow(
                        importedCount == nil ? "Choose config.json" : "Loaded \(importedCount!) modules",
                        subtitle: "Restores enabled modules, shortcuts, and preferences."
                    ) {
                        Button("Choose File") { importFile() }
                    }
                }
            } else {
                ScrollView {
                    GroupedSection {
                        ForEach(Array(host.modules.enumerated()), id: \.element.id) { idx, mod in
                            if idx > 0 { InsetDivider() }
                            SettingsRow(mod.name, subtitle: mod.summary) {
                                Toggle("", isOn: Binding(
                                    get: { selectedIDs.contains(mod.id) },
                                    set: { on in
                                        if on { selectedIDs.insert(mod.id) } else { selectedIDs.remove(mod.id) }
                                    }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                            }
                        }
                    }
                }
                .frame(maxHeight: 230)
            }

            if neededPermissions.contains(.accessibility) {
                GroupedSection {
                    SettingsRow("Accessibility", subtitle: "Needed for your selected modules.") {
                        if host.permissionCenter.hasFullAccessibility {
                            Text("Granted")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Button("Grant") {
                                host.permissionCenter.request(.accessibility)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Spacer()

            HStack {
                Spacer()
                Button("Continue") {
                    finishSetup()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 460, height: 480)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            host.permissionCenter.refresh()
        }
    }

    private var neededPermissions: Set<SystemPermission> {
        var result: Set<SystemPermission> = []
        let activeIDs = mode == .restore ? Set(host.configStore.config.enabledModules) : selectedIDs
        for mod in host.modules where activeIDs.contains(mod.id) {
            result.formUnion(mod.requiredPermissions)
        }
        return result
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try host.configStore.importConfig(from: url)
                importedCount = host.configStore.config.enabledModules.count
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func finishSetup() {
        if mode == .fresh {
            for mod in host.modules {
                host.configStore.setModuleEnabled(mod.id, enabled: selectedIDs.contains(mod.id))
            }
        }
        host.configStore.setOnboardingCompleted(true)
        Task {
            await host.reconcileAll()
            onFinish()
        }
    }
}
