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
    @State private var searchText: String = ""
    @State private var shortcutFilter: String = ""
    @State private var cachedConfigJSON: String = ""
    @State private var importError: String?

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("Overview") {
                    sidebarRow("All Modules", systemImage: "square.grid.2x2", destination: .modules)
                    sidebarRow("Shortcuts", systemImage: "command", destination: .shortcuts, badgeCount: activeConflictCount)
                    sidebarRow("Permissions", systemImage: "lock.shield", destination: .permissions)
                    sidebarRow("Config & Sync", systemImage: "doc.text", destination: .config)
                }

                ForEach(ModuleCategory.allCases) { category in
                    let mods = filteredModules(in: category)
                    if !mods.isEmpty {
                        Section(category.title) {
                            ForEach(mods, id: \.id) { mod in
                                let enabled = host.configStore.isModuleEnabled(mod.id)
                                HStack(spacing: 8) {
                                    Image(systemName: mod.symbolName)
                                        .frame(width: 16)
                                        .foregroundStyle(enabled ? Color.accentColor : Color.secondary)
                                    Text(mod.name)
                                        .foregroundStyle(enabled ? .primary : .secondary)
                                    Spacer()
                                    if enabled {
                                        Circle()
                                            .fill(statusDotColor(for: mod.id))
                                            .frame(width: 6, height: 6)
                                    }
                                }
                                .tag(SettingsDestination.module(mod.id))
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .searchable(text: $searchText, placement: .sidebar, prompt: "Filter modules")
            .navigationSplitViewColumnWidth(min: 205, ideal: 225, max: 260)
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
        .frame(minWidth: 780, minHeight: 540)
        .onAppear {
            host.permissionCenter.beginActivePolling()
            host.hotkeyRegistry.refreshSystemHotkeys()
            cachedConfigJSON = host.configStore.prettyJSONString()
        }
        .onDisappear {
            host.permissionCenter.endActivePolling()
        }
        .onChange(of: selection) { _, newSel in
            if newSel == .config {
                cachedConfigJSON = host.configStore.prettyJSONString()
            } else if newSel == .shortcuts {
                host.hotkeyRegistry.refreshSystemHotkeys()
            }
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

    private var activeConflictCount: Int {
        host.hotkeyRegistry.allActiveConflicts().count
    }

    private func filteredModules(in category: ModuleCategory) -> [any UtilityModule] {
        let mods = host.modules(in: category)
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return mods }
        return mods.filter { mod in
            mod.name.lowercased().contains(query)
                || mod.summary.lowercased().contains(query)
                || mod.keywords.contains(where: { $0.lowercased().contains(query) })
        }
    }

    private func sidebarRow(
        _ title: String,
        systemImage: String,
        destination: SettingsDestination,
        badgeCount: Int = 0
    ) -> some View {
        HStack {
            Label(title, systemImage: systemImage)
            Spacer()
            if badgeCount > 0 {
                Text("\(badgeCount)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color.orange, in: Capsule())
            }
        }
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

    // MARK: - Modules Overview

    private var modulesOverview: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Modules")
                        .font(.title3.weight(.semibold))
                    let activeCount = host.modules.filter { host.state(for: $0.id).isRunning }.count
                    Text("\(activeCount) of \(host.modules.count) running")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if let warning = host.lastTapWarning {
                GroupedSection {
                    SettingsRow("Event Tap Warning", subtitle: warning) {
                        Button("Check Permissions") {
                            selection = .permissions
                        }
                        .controlSize(.small)
                    }
                }
            }

            ForEach(ModuleCategory.allCases) { category in
                let mods = filteredModules(in: category)
                if !mods.isEmpty {
                    GroupedSection(category.title) {
                        ForEach(Array(mods.enumerated()), id: \.element.id) { idx, mod in
                            if idx > 0 { InsetDivider() }
                            HStack(spacing: 12) {
                                Image(systemName: mod.symbolName)
                                    .font(.system(size: 16))
                                    .frame(width: 24)
                                    .foregroundStyle(host.configStore.isModuleEnabled(mod.id) ? Color.accentColor : Color.secondary)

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
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                        }
                    }
                }
            }

            GroupedSection("General") {
                SettingsRow("Launch Rig at Login", subtitle: "Start automatically when you sign in to macOS.") {
                    Toggle("", isOn: Binding(
                        get: { host.configStore.config.launchAtLogin },
                        set: { host.setLaunchAtLogin($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                InsetDivider()
                SettingsRow("Updates", subtitle: "Version \(appVersionString)") {
                    Button("Check for Updates") {
                        updater.checkForUpdates()
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: - Module Detail

    private func moduleDetailPane(_ mod: any UtilityModule) -> some View {
        let enabled = host.configStore.isModuleEnabled(mod.id)
        let state = host.state(for: mod.id)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: mod.symbolName)
                    .font(.title2)
                    .foregroundStyle(enabled ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(mod.name)
                        .font(.title3.weight(.semibold))
                    Text(mod.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if mod.supportsControlCenter {
                    Button {
                        let pinned = host.configStore.isPinnedInControlCenter(mod.id)
                        host.configStore.setPinnedInControlCenter(mod.id, pinned: !pinned)
                    } label: {
                        Label(
                            host.configStore.isPinnedInControlCenter(mod.id) ? "Pinned" : "Pin to Menu",
                            systemImage: host.configStore.isPinnedInControlCenter(mod.id) ? "pin.fill" : "pin"
                        )
                    }
                    .controlSize(.small)
                }
                Toggle("", isOn: Binding(
                    get: { enabled },
                    set: { on in
                        Task { await host.setModuleEnabled(mod.id, enabled: on) }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }

            if case .needsPermission(let missing) = state {
                GroupedSection {
                    ForEach(Array(missing.sorted { $0.displayName < $1.displayName }.enumerated()), id: \.element.id) { idx, perm in
                        if idx > 0 { InsetDivider() }
                        SettingsRow(
                            "\(perm.displayName) Required",
                            subtitle: perm.explanation
                        ) {
                            Button("Grant \(perm.displayName)") {
                                host.permissionCenter.request(perm)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                }
            } else if case .circuitOpen(let reason) = state {
                GroupedSection {
                    SettingsRow("Module Paused", subtitle: reason) {
                        Button("Reset & Restart") {
                            Task { await host.resetCircuitBreaker(moduleID: mod.id) }
                        }
                        .controlSize(.small)
                    }
                }
            } else if case .error(let msg) = state {
                GroupedSection {
                    SettingsRow("Error", subtitle: msg) {
                        Button("Retry") {
                            Task { await host.reconcile(moduleID: mod.id) }
                        }
                        .controlSize(.small)
                    }
                }
            }

            mod.makeSettingsView(context: host.context)
                .opacity(enabled ? 1.0 : 0.55)
                .disabled(!enabled)
        }
    }

    // MARK: - Shortcuts & Conflict Inspector

    private var shortcutsPane: some View {
        let conflicts = host.hotkeyRegistry.allActiveConflicts()
        let query = shortcutFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Shortcuts & Conflict Inspector")
                        .font(.title3.weight(.semibold))
                    Text("Active Rig shortcuts pause automatically while recording a new binding.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                TextField("Filter shortcuts", text: $shortcutFilter)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
                Button("Rescan macOS") {
                    host.hotkeyRegistry.refreshSystemHotkeys()
                }
                .controlSize(.small)
            }

            if !conflicts.isEmpty {
                GroupedSection("Active Shortcut Conflicts (\(conflicts.count))") {
                    ForEach(Array(conflicts.enumerated()), id: \.element.id) { idx, item in
                        if idx > 0 { InsetDivider() }
                        SettingsRow(
                            "\(item.moduleName): \(item.actionTitle)",
                            subtitle: "\(item.spec.displayString) — \(item.reason)"
                        ) {
                            Button("Clear") {
                                host.hotkeyRegistry.updateShortcut(nil, for: item.actionID)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }

            ForEach(host.modules, id: \.id) { mod in
                let descs = host.hotkeyRegistry.descriptors.filter { d in
                    d.moduleID == mod.id && (
                        query.isEmpty
                        || d.actionTitle.lowercased().contains(query)
                        || d.moduleName.lowercased().contains(query)
                    )
                }
                if !descs.isEmpty {
                    GroupedSection("\(mod.name)\(host.configStore.isModuleEnabled(mod.id) ? "" : " (Disabled)")") {
                        ForEach(Array(descs.enumerated()), id: \.element.id) { idx, desc in
                            if idx > 0 { InsetDivider() }
                            let conflict = host.hotkeyRegistry.conflictDescription(for: desc.id)
                            SettingsRow(desc.actionTitle, subtitle: conflict) {
                                HStack(spacing: 8) {
                                    KeycapRecorder(
                                        spec: Binding(
                                            get: { host.configStore.hotkey(for: desc.id) },
                                            set: { host.hotkeyRegistry.updateShortcut($0, for: desc.id) }
                                        ),
                                        host: host,
                                        conflictText: conflict
                                    )
                                    if mod.defaultHotkeys[desc.id] != host.configStore.hotkey(for: desc.id) {
                                        Button("Reset") {
                                            host.hotkeyRegistry.resetShortcutToDefault(for: desc.id)
                                        }
                                        .buttonStyle(.borderless)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Permissions

    private var permissionsPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Permissions")
                        .font(.title3.weight(.semibold))
                    Text("Rig requests permissions just-in-time only for modules you enable.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Refresh") {
                    host.permissionCenter.refresh()
                    host.helperManager.refreshStatus()
                }
                .controlSize(.small)
            }

            GroupedSection("macOS Privacy & System Access") {
                ForEach(Array(SystemPermission.allCases.enumerated()), id: \.element.id) { idx, perm in
                    if idx > 0 { InsetDivider() }
                    let users = host.modules
                        .filter { $0.requiredPermissions.contains(perm) || $0.optionalPermissions.contains(perm) }
                        .map(\.name)
                    let subtitle = users.isEmpty
                        ? perm.explanation
                        : "\(perm.explanation) Used by: \(users.joined(separator: ", "))."

                    SettingsRow(perm.displayName, subtitle: subtitle) {
                        if perm == .systemHelper {
                            helperAccessoryView
                        } else if host.permissionCenter.isGranted(perm) {
                            StatusBadge("Granted", color: .green)
                        } else {
                            HStack(spacing: 8) {
                                Button("Open Settings") {
                                    host.permissionCenter.openSystemSettings(for: perm)
                                }
                                .controlSize(.small)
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

            if host.permissionCenter.accessibilityLooksStale {
                GroupedSection("Troubleshooting") {
                    SettingsRow(
                        "Accessibility looks stale after an update",
                        subtitle: "Remove and re-add Rig in System Settings, then relaunch."
                    ) {
                        Button("Relaunch Rig") {
                            host.permissionCenter.relaunchApplication()
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var helperAccessoryView: some View {
        switch host.helperManager.status {
        case .enabled:
            HStack(spacing: 8) {
                StatusBadge("Active", color: .green)
                Button("Uninstall") {
                    Task {
                        await host.helperManager.uninstall()
                        host.permissionCenter.refresh()
                    }
                }
                .controlSize(.small)
            }
        case .requiresApproval:
            Button("Approve in Login Items") {
                host.helperManager.installOrApprove()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        case .notRegistered, .notFound:
            Button("Install Helper") {
                host.helperManager.installOrApprove()
                host.permissionCenter.refresh()
            }
            .controlSize(.small)
        }
    }

    // MARK: - Config & Sync

    private var configPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Config & Sync")
                .font(.title3.weight(.semibold))

            GroupedSection("Configuration File") {
                SettingsRow("Location", subtitle: host.configStore.configFileURL.path) {
                    HStack(spacing: 8) {
                        Button("Reveal") {
                            NSWorkspace.shared.activateFileViewerSelecting([host.configStore.configFileURL])
                        }
                        .controlSize(.small)
                        Button("Change Folder") {
                            chooseConfigFolder()
                        }
                        .controlSize(.small)
                        if host.configStore.isUsingCustomLocation {
                            Button("Default") {
                                host.configStore.setConfigFolder(nil)
                                cachedConfigJSON = host.configStore.prettyJSONString()
                            }
                            .controlSize(.small)
                        }
                    }
                }
                InsetDivider()
                SettingsRow("Backup & Restore", subtitle: "Portable JSON with schema v\(RigConfig.currentSchemaVersion) migration.") {
                    HStack(spacing: 8) {
                        Button("Export") { exportConfig() }
                            .controlSize(.small)
                        Button("Import") { importConfig() }
                            .controlSize(.small)
                    }
                }
            }

            GroupedSection("Preview (config.json)") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Spacer()
                        Button("Refresh Preview") {
                            cachedConfigJSON = host.configStore.prettyJSONString()
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }
                    ScrollView {
                        Text(cachedConfigJSON)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 220)
                }
                .padding(12)
            }
        }
    }

    // MARK: - Helpers

    private func statusDotColor(for id: String) -> Color {
        switch host.state(for: id) {
        case .running: return .green
        case .needsPermission: return .orange
        case .circuitOpen, .error: return .red
        case .stopped: return .secondary
        }
    }

    @ViewBuilder
    private func moduleStatusLabel(for id: String) -> some View {
        switch host.state(for: id) {
        case .running:
            StatusBadge("Running", color: .green)
        case .needsPermission:
            StatusBadge("Permission", color: .orange)
        case .circuitOpen:
            StatusBadge("Paused", color: .red)
        case .error:
            StatusBadge("Error", color: .red)
        case .stopped:
            EmptyView()
        }
    }

    private var appVersionString: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.0.0"
    }

    private func chooseConfigFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            host.configStore.setConfigFolder(url)
            cachedConfigJSON = host.configStore.prettyJSONString()
        }
    }

    private func exportConfig() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "config.json"
        if panel.runModal() == .OK, let url = panel.url {
            try? host.configStore.exportConfig(to: url)
        }
    }

    private func importConfig() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try host.configStore.importConfig(from: url)
                cachedConfigJSON = host.configStore.prettyJSONString()
                Task { await host.reconcileAll() }
            } catch {
                importError = error.localizedDescription
            }
        }
    }
}
