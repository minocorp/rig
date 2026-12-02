import AppKit
import SwiftUI
import UniformTypeIdentifiers
import CoreKit
import CoreUI

enum SettingsDestination: Hashable {
    case modules
    case shortcuts
    case permissions
    case config
    case module(String)
}

struct SettingsView: View {
    let host: ModuleHost
    let updater: SparkleUpdater

    @State private var selection: SettingsDestination = .modules
    @State private var importError: String?

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section {
                    sidebarRow("Modules", systemImage: "square.grid.2x2", destination: .modules)
                    sidebarRow("Shortcuts", systemImage: "command", destination: .shortcuts)
                    sidebarRow("Permissions", systemImage: "lock.shield", destination: .permissions)
                    sidebarRow("Config", systemImage: "doc.text", destination: .config)
                }

                Section("Modules") {
                    ForEach(host.modules, id: \.id) { mod in
                        let enabled = host.configStore.isModuleEnabled(mod.id)
                        Text(mod.name)
                            .foregroundStyle(enabled ? .primary : .secondary)
                            .tag(SettingsDestination.module(mod.id))
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 185, ideal: 200, max: 230)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    detailContent
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 720, minHeight: 500)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            host.permissionCenter.refresh()
        }
        .alert("Import Failed", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("OK", role: .cancel) { importError = nil }
        } message: {
            Text(importError ?? "")
        }
    }

    private func sidebarRow(_ title: String, systemImage: String, destination: SettingsDestination) -> some View {
        Label(title, systemImage: systemImage)
            .tag(destination)
    }

    @ViewBuilder
    private var detailContent: some View {
        switch selection {
        case .modules:
            modulesOverview
        case .shortcuts:
            shortcutsPane
        case .permissions:
            permissionsPane
        case .config:
            configPane
        case .module(let id):
            if let mod = host.module(id: id) {
                moduleDetailPane(mod)
            }
        }
    }

    private var modulesOverview: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Modules")
                .font(.title3.weight(.semibold))

            GroupedSection {
                ForEach(Array(host.modules.enumerated()), id: \.element.id) { idx, mod in
                    if idx > 0 { InsetDivider() }
                    HStack(spacing: 12) {
                        Button {
                            selection = .module(mod.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(mod.name)
                                    .font(.body.weight(.medium))
                                Text(mod.summary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        moduleStatusLabel(for: mod.id)

                        Toggle("", isOn: Binding(
                            get: { host.configStore.isModuleEnabled(mod.id) },
                            set: { on in
                                Task { await host.setModuleEnabled(mod.id, enabled: on) }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }
        }
    }

    @ViewBuilder
    private func moduleStatusLabel(for moduleID: String) -> some View {
        switch host.state(for: moduleID) {
        case .needsPermission:
            Text("Needs permission")
                .font(.caption)
                .foregroundStyle(.orange)
        case .circuitOpen:
            Text("Paused")
                .font(.caption)
                .foregroundStyle(.orange)
        case .error:
            Text("Error")
                .font(.caption)
                .foregroundStyle(.red)
        case .stopped, .running:
            EmptyView()
        }
    }

    private func moduleDetailPane(_ mod: any UtilityModule) -> some View {
        let enabled = host.configStore.isModuleEnabled(mod.id)
        let state = host.state(for: mod.id)

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(mod.name)
                        .font(.title3.weight(.semibold))
                    Text(mod.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { enabled },
                    set: { on in
                        Task { await host.setModuleEnabled(mod.id, enabled: on) }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }

            switch state {
            case .needsPermission(let missing):
                GroupedSection {
                    ForEach(Array(missing), id: \.rawValue) { perm in
                        SettingsRow("\(perm.displayName) permission is required") {
                            Button("Grant") {
                                host.permissionCenter.request(perm)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                }
            case .circuitOpen(let reason):
                GroupedSection {
                    SettingsRow("Module paused", subtitle: reason) {
                        Button("Try Again") {
                            Task { await host.resetCircuitBreaker(moduleID: mod.id) }
                        }
                        .controlSize(.small)
                    }
                }
            case .error(let msg):
                GroupedSection {
                    SettingsRow("Error", subtitle: msg) {
                        Button("Retry") {
                            Task { await host.reconcile(moduleID: mod.id) }
                        }
                        .controlSize(.small)
                    }
                }
            case .stopped, .running:
                EmptyView()
            }

            mod.makeSettingsView(context: host.context)
                .opacity(enabled ? 1.0 : 0.55)
        }
    }

    private var shortcutsPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Shortcuts")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button("Refresh System Shortcuts") {
                    host.hotkeyRegistry.refreshSystemHotkeys()
                }
                .controlSize(.small)
            }

            if host.hotkeyRegistry.descriptors.isEmpty {
                GroupedSection {
                    SettingsRow("No shortcuts registered yet", subtitle: "Enable Window Manager, Window Switcher, or Keep Awake to configure shortcuts.") {
                        EmptyView()
                    }
                }
            } else {
                GroupedSection {
                    ForEach(Array(host.hotkeyRegistry.descriptors.enumerated()), id: \.element.id) { idx, desc in
                        if idx > 0 { InsetDivider() }
                        let conflict = host.hotkeyRegistry.conflictDescription(for: desc.id)
                        SettingsRow(desc.actionTitle, subtitle: conflict ?? desc.moduleName) {
                            KeycapRecorder(spec: Binding(
                                get: { host.configStore.hotkey(for: desc.id) },
                                set: { host.hotkeyRegistry.updateShortcut($0, for: desc.id) }
                            ))
                        }
                    }
                }
            }
        }
    }

    private var permissionsPane: some View {
        let perms = host.permissionCenter
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Permissions")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button("Refresh") {
                    perms.refresh()
                }
                .controlSize(.small)
            }

            GroupedSection {
                SettingsRow(
                    "Accessibility",
                    subtitle: "Required for Window Manager, Window Switcher, Mouse, and External Display."
                ) {
                    if perms.hasFullAccessibility {
                        Text("Granted")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Button("Grant") {
                            perms.request(.accessibility)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }

                if perms.accessibilityLooksStale {
                    InsetDivider()
                    SettingsRow(
                        "Permission stopped working after an update?",
                        subtitle: "Remove Rig from Accessibility in System Settings and add it again."
                    ) {
                        Button("Open Settings") {
                            perms.openSystemSettings(for: .accessibility)
                        }
                        .controlSize(.small)
                    }
                }

                InsetDivider()

                SettingsRow(
                    "Screen Recording",
                    subtitle: "Optional. Only needed for live window thumbnails. Relaunch Rig after granting."
                ) {
                    if perms.screenRecordingGranted {
                        Text("Granted")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 8) {
                            Button("Open Settings") {
                                perms.request(.screenRecording)
                            }
                            .controlSize(.small)
                            Button("Relaunch") {
                                perms.relaunchApplication()
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    private var configPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Config")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button("Import") { importConfig() }
                Button("Export") { exportConfig() }
                    .buttonStyle(.borderedProminent)
            }

            GroupedSection {
                SettingsRow("Launch Rig at login") {
                    Toggle("", isOn: Binding(
                        get: { host.configStore.config.launchAtLogin },
                        set: { host.setLaunchAtLogin($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                InsetDivider()
                SettingsRow("Config file", subtitle: host.configStore.configFileURL.path) {
                    HStack(spacing: 8) {
                        Button("Change Folder") { chooseConfigFolder() }
                        if host.configStore.isUsingCustomLocation {
                            Button("Reset") { host.configStore.setConfigFolder(nil) }
                        }
                    }
                }
                if updater.canCheckForUpdates {
                    InsetDivider()
                    SettingsRow("Software Updates") {
                        Button("Check for Updates") {
                            updater.checkForUpdates()
                        }
                    }
                }
            }

            GroupedSection("Preview") {
                ScrollView(.horizontal) {
                    Text(host.configStore.prettyJSONString())
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(12)
                }
                .frame(maxHeight: 240)
            }
        }
    }

    private func chooseConfigFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            host.configStore.setConfigFolder(url)
            Task { await host.reconcileAll() }
        }
    }

    private func exportConfig() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "config.json"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try host.configStore.exportConfig(to: url)
            } catch {
                importError = error.localizedDescription
            }
        }
    }

    private func importConfig() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try host.configStore.importConfig(from: url)
                Task { await host.reconcileAll() }
            } catch {
                importError = error.localizedDescription
            }
        }
    }
}
