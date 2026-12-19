import AppKit
import SwiftUI
import UniformTypeIdentifiers
import CoreKit
import CoreUI

struct GeneralPane: View {
    let host: ModuleHost
    let updater: SparkleUpdater

    @State private var importError: String?

    private var store: ConfigStore { host.configStore }

    var body: some View {
        Form {
            if let issue = store.loadIssue {
                Section {
                    SettingsNotice(issue.message, severity: .error, actionTitle: "Try Again") {
                        Task { await store.reloadFromDisk() }
                    }
                    Button("Use Default Settings") { store.startFresh() }
                }
            }
            if let error = host.launchAtLoginError {
                Section {
                    SettingsNotice("Open at login could not be changed: \(error)")
                }
            }
            Section {
                SettingsToggle("Open at login", isOn: Binding(
                    get: { store.config.launchAtLogin },
                    set: { host.setLaunchAtLogin($0) }
                ))
                LabeledContent("Version \(appVersion)") {
                    Button("Check for Updates…") { updater.checkForUpdates() }
                }
            }
            Section("Settings file") {
                LabeledContent {
                    HStack {
                        Menu("Change") {
                            Button("Choose Folder…", action: chooseFolder)
                            Button("Use Default Location") { Task { await store.setConfigFolder(nil) } }
                                .disabled(!store.isUsingCustomLocation)
                        }
                        .menuStyle(.button)
                        .fixedSize()
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([store.configFileURL])
                        }
                    }
                } label: {
                    Text("Location")
                    Text((store.configFileURL.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                LabeledContent("Back up or move to another Mac") {
                    HStack {
                        Button("Import…", action: importConfig)
                        Button("Export…", action: exportConfig)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 340)
        .alert("Couldn’t Import Settings", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importError ?? "")
        }
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            Task { await store.setConfigFolder(url) }
        }
    }

    private func exportConfig() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "config.json"
        if panel.runModal() == .OK, let url = panel.url {
            try? store.exportConfig(to: url)
        }
    }

    private func importConfig() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try store.importConfig(from: url)
            Task { await host.reconcileAll() }
        } catch {
            importError = error.localizedDescription
        }
    }
}

struct ModulesPane: View {
    let host: ModuleHost
    @Bindable var navigator: SettingsNavigator

    var body: some View {
        HStack(spacing: 0) {
            List(selection: $navigator.selectedModuleID) {
                ForEach(host.modules, id: \.id) { module in
                    ModuleListRow(host: host, module: module)
                        .tag(module.id)
                }
            }
            .listStyle(.sidebar)
            .frame(width: 230)

            Divider()

            if let id = navigator.selectedModuleID, let module = host.module(id: id) {
                ModuleDetail(host: host, module: module, navigator: navigator)
                    .id(id)
            } else {
                ContentUnavailableView("No Module Selected", systemImage: "square.grid.2x2")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 800, height: 580)
        .onAppear { host.permissionCenter.beginActivePolling() }
        .onDisappear { host.permissionCenter.endActivePolling() }
    }
}

private struct ModuleListRow: View {
    let host: ModuleHost
    let module: any UtilityModule

    var body: some View {
        let enabled = host.configStore.isModuleEnabled(module.id)
        HStack(spacing: 8) {
            Toggle(module.name, isOn: host.enabledBinding(for: module.id))
                .toggleStyle(.checkbox)
                .labelsHidden()
            Image(systemName: module.symbolName)
                .foregroundStyle(enabled ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 18)
            Text(module.name)
                .foregroundStyle(enabled ? .primary : .secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            if let attention = host.state(for: module.id).attention {
                Image(systemName: attention.symbolName)
                    .foregroundStyle(attention.tint)
                    .imageScale(.small)
            }
        }
    }
}

private struct ModuleDetail: View {
    let host: ModuleHost
    let module: any UtilityModule
    let navigator: SettingsNavigator

    var body: some View {
        let enabled = host.configStore.isModuleEnabled(module.id)
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: module.symbolName)
                        .font(.title2)
                        .foregroundStyle(.tint)
                        .frame(width: 32)
                    Text(module.name)
                        .font(.headline)
                    Spacer()
                    Toggle(module.name, isOn: host.enabledBinding(for: module.id))
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
            }

            statusSection

            Group {
                module.makeSettingsView(host.context)
            }
            .disabled(!enabled)

            if hasShortcuts {
                Section {
                    LabeledContent("Shortcuts") {
                        Button("Edit Shortcuts…") { navigator.showShortcuts(for: module) }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var hasShortcuts: Bool {
        host.hotkeyRegistry.descriptors.contains { $0.moduleID == module.id }
    }

    @ViewBuilder
    private var statusSection: some View {
        switch host.state(for: module.id) {
        case .needsPermission(let missing):
            Section {
                ForEach(missing.sorted { $0.displayName < $1.displayName }) { permission in
                    PermissionNotice(permission, center: host.permissionCenter)
                }
            }
        case .failed(let reason, let nextRetry):
            Section {
                SettingsNotice(Self.failureMessage(reason, nextRetry: nextRetry), severity: .error, actionTitle: "Try Again") {
                    Task { await host.retry(moduleID: module.id) }
                }
            }
        case .quarantined(let summary):
            Section {
                SettingsNotice("Turned off after crashing \(summary.crashCount) times", severity: .error, actionTitle: "Turn On Again") {
                    Task { await host.clearQuarantine(moduleID: module.id) }
                }
            }
        case .safeMode:
            Section {
                SettingsNotice("Rig started in safe mode after crashing repeatedly, so this module is off.", severity: .error, actionTitle: "Leave Safe Mode") {
                    Task { await host.exitSafeMode() }
                }
            }
        case .running(.degraded(let reason)):
            Section {
                SettingsNotice(reason)
            }
        case .running(.ok), .off, .starting:
            EmptyView()
        }
    }

    private static func failureMessage(_ reason: ModuleFailureReason, nextRetry: Date?) -> String {
        guard let nextRetry else {
            return "\(reason.description). Rig stopped retrying."
        }
        let seconds = max(1, Int(nextRetry.timeIntervalSinceNow.rounded()))
        return "\(reason.description). Rig tries again in \(seconds) s."
    }
}

struct ShortcutsPane: View {
    let host: ModuleHost
    @Bindable var navigator: SettingsNavigator

    var body: some View {
        let groups = visibleGroups
        Form {
            ForEach(groups, id: \.module.id) { group in
                Section(group.module.name) {
                    ForEach(group.descriptors) { descriptor in
                        ShortcutRow(host: host, module: group.module, descriptor: descriptor)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .overlay {
            if groups.isEmpty {
                ContentUnavailableView(navigator.shortcutQuery.isEmpty ? "No Shortcuts" : "No Results", systemImage: "command")
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            TextField("Search", text: $navigator.shortcutQuery)
                .textFieldStyle(.roundedBorder)
                .padding([.horizontal, .top], 20)
        }
        .frame(width: 560, height: 560)
        .onAppear { host.hotkeyRegistry.refreshSystemHotkeys() }
    }

    private var visibleGroups: [(module: any UtilityModule, descriptors: [HotkeyDescriptor])] {
        let query = navigator.shortcutQuery.trimmingCharacters(in: .whitespaces)
        return host.modules.compactMap { module in
            guard host.configStore.isModuleEnabled(module.id) else { return nil }
            let moduleMatches = query.isEmpty || module.name.localizedCaseInsensitiveContains(query)
            let descriptors = host.hotkeyRegistry.descriptors.filter {
                $0.moduleID == module.id && (moduleMatches || $0.actionTitle.localizedCaseInsensitiveContains(query))
            }
            return descriptors.isEmpty ? nil : (module, descriptors)
        }
    }
}

private struct ShortcutRow: View {
    let host: ModuleHost
    let module: any UtilityModule
    let descriptor: HotkeyDescriptor

    var body: some View {
        let current = host.configStore.hotkey(for: descriptor.id)
        LabeledContent(descriptor.actionTitle) {
            KeycapRecorder(
                spec: Binding(
                    get: { current },
                    set: { host.hotkeyRegistry.updateShortcut($0, for: descriptor.id) }
                ),
                host: host,
                conflictText: host.hotkeyRegistry.conflictDescription(for: descriptor.id)
            )
        }
        .contextMenu {
            Button("Clear Shortcut") {
                host.hotkeyRegistry.updateShortcut(nil, for: descriptor.id)
            }
            .disabled(current == nil)
            Button("Reset to Default") {
                host.hotkeyRegistry.resetShortcutToDefault(for: descriptor.id)
            }
            .disabled(module.defaultHotkeys[descriptor.id] == current)
        }
    }
}

struct PermissionsPane: View {
    let host: ModuleHost

    /// Event tap lanes that handlers want but that are not running (§4).
    private var inputWarning: String? {
        let lanes = host.troubledLanes
        guard !lanes.isEmpty else { return nil }
        let blocked = lanes.contains { _, state in
            if case .blocked = state { return true }
            return false
        }
        if blocked {
            return "Keyboard and mouse features are paused until Rig has Accessibility access."
        }
        let names = lanes.map { $0.0.rawValue }.joined(separator: ", ")
        return "Rig is restarting its \(names) event monitoring. Keyboard and mouse features resume on their own."
    }

    var body: some View {
        let permissions = relevantPermissions
        Form {
            if let warning = inputWarning {
                Section {
                    SettingsNotice(warning)
                }
            }
            if host.permissionCenter.accessibilityLimitedToSomeApps {
                Section {
                    SettingsNotice("Rig can control only some apps. Its features work with whichever app is in front, so allow Rig to control all apps.", actionTitle: "Open System Settings…") {
                        host.permissionCenter.request(.accessibility)
                    }
                }
            }
            if host.permissionCenter.accessibilityLooksStale {
                Section {
                    SettingsNotice("Accessibility stopped working after an update. Remove Rig from the list in System Settings, add it again, then relaunch.", actionTitle: "Relaunch") {
                        host.permissionCenter.relaunchApplication()
                    }
                }
            }
            if !permissions.isEmpty {
                Section {
                    ForEach(permissions) { permission in
                        LabeledContent {
                            accessory(for: permission)
                        } label: {
                            Label {
                                Text(permission.displayName)
                                Text(users(of: permission))
                            } icon: {
                                Image(systemName: permission.symbolName)
                                    .frame(width: 22)
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .overlay {
            if permissions.isEmpty {
                ContentUnavailableView("No Permissions Needed", systemImage: "hand.raised")
            }
        }
        .frame(width: 560, height: 420)
        .onAppear {
            host.permissionCenter.refresh()
            host.helperManager.refreshStatus()
            host.permissionCenter.beginActivePolling()
        }
        .onDisappear { host.permissionCenter.endActivePolling() }
    }

    private var enabledModules: [any UtilityModule] {
        host.modules.filter { host.configStore.isModuleEnabled($0.id) }
    }

    private var relevantPermissions: [SystemPermission] {
        let used = enabledModules.reduce(into: Set<SystemPermission>()) {
            $0.formUnion($1.requiredPermissions.union($1.optionalPermissions))
        }
        return SystemPermission.allCases.filter(used.contains)
    }

    private func users(of permission: SystemPermission) -> String {
        enabledModules
            .filter { $0.requiredPermissions.contains(permission) || $0.optionalPermissions.contains(permission) }
            .map(\.name)
            .joined(separator: ", ")
    }

    @ViewBuilder
    private func accessory(for permission: SystemPermission) -> some View {
        if permission == .systemHelper {
            switch host.helperManager.status {
            case .enabled:
                Button("Uninstall") {
                    Task {
                        await host.helperManager.uninstall()
                        host.permissionCenter.refresh()
                    }
                }
            case .requiresApproval:
                Button("Approve in System Settings…") { host.helperManager.installOrApprove() }
            case .notRegistered, .notFound:
                Button("Install…") {
                    host.helperManager.installOrApprove()
                    host.permissionCenter.refresh()
                }
            }
        } else if host.permissionCenter.isGranted(permission) {
            Label("Allowed", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.secondary)
        } else {
            Button("Open System Settings…") { host.permissionCenter.request(permission) }
        }
    }
}

private struct StateAttention {
    let symbolName: String
    let tint: Color
}

private extension ModuleState {
    var attention: StateAttention? {
        switch self {
        case .needsPermission, .running(.degraded): return StateAttention(symbolName: "exclamationmark.triangle.fill", tint: .orange)
        case .failed, .quarantined, .safeMode: return StateAttention(symbolName: "xmark.octagon.fill", tint: .red)
        case .running(.ok), .off, .starting: return nil
        }
    }
}

extension ModuleHost {
    func enabledBinding(for id: String) -> Binding<Bool> {
        Binding(
            get: { self.configStore.isModuleEnabled(id) },
            set: { enabled in Task { await self.setModuleEnabled(id, enabled: enabled) } }
        )
    }
}
