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
        win.setContentSize(NSSize(width: 520, height: 560))
        win.center()
        win.isReleasedWhenClosed = false
        self.window = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }
}

private struct OnboardingView: View {
    enum Mode { case fresh, restore }

    let host: ModuleHost
    let onFinish: () -> Void

    @State private var mode: Mode = .fresh
    @State private var selectedIDs: Set<String> = [
        RigModuleID.windowManager,
        RigModuleID.windowSwitcher,
        RigModuleID.clipboard,
        RigModuleID.audioControl,
        RigModuleID.systemMonitor,
        RigModuleID.keepAwake,
        RigModuleID.menuBar
    ]
    @State private var importedCount: Int?
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Set up Rig")
                    .font(.title2.weight(.semibold))
                Text("Pick the macOS utilities you want active. Disabled modules use zero resources and request no permissions.")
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
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(ModuleCategory.allCases) { category in
                            let mods = host.modules(in: category)
                            if !mods.isEmpty {
                                GroupedSection(category.title) {
                                    ForEach(Array(mods.enumerated()), id: \.element.id) { idx, mod in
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
                                            .controlSize(.small)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 280)
            }

            if !neededPermissions.isEmpty {
                GroupedSection("Required for Selected Modules") {
                    ForEach(Array(neededPermissions.sorted { $0.displayName < $1.displayName }.enumerated()), id: \.element.id) { idx, perm in
                        if idx > 0 { InsetDivider() }
                        SettingsRow(perm.displayName, subtitle: perm.explanation) {
                            if host.permissionCenter.isGranted(perm) {
                                StatusBadge("Granted", color: .green)
                            } else {
                                Button("Grant") {
                                    host.permissionCenter.request(perm)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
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
                Button("Select All") {
                    selectedIDs = Set(host.modules.map(\.id))
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .opacity(mode == .fresh ? 1 : 0)

                Spacer()

                Button("Continue") {
                    finishSetup()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 520, height: 560)
        .onAppear {
            host.permissionCenter.beginActivePolling()
        }
        .onDisappear {
            host.permissionCenter.endActivePolling()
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
        host.configStore.flushNow()
        Task {
            await host.reconcileAll()
            onFinish()
        }
    }
}
