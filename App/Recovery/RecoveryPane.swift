import AppKit
import SwiftUI
import UniformTypeIdentifiers
import CoreKit
import CoreUI

/// Settings > Recovery: automatic recovery, modules turned off after crashes, recent
/// crashes and diagnostics export (§2.1, §2.4, §10.2).
struct RecoveryPane: View {
    let recovery: RecoveryCenter

    @State private var exportMessage: LocalizedStringResource?
    @State private var isExporting = false

    var body: some View {
        Form {
            autoRecoverySection
            attentionSection
            crashesSection
            Section {
                LabeledContent {
                    Button("Export Diagnostics…", action: export)
                        .disabled(isExporting)
                } label: {
                    Text("Diagnostics")
                    Text("A zip of the crash ledger, recent crash reports, Rig’s log from this session and module states, to attach to an issue.")
                }
                if let exportMessage {
                    Text(exportMessage)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: SettingsPane.width, height: 520)
        .onAppear { recovery.reload() }
    }

    // MARK: Sections

    private var autoRecoverySection: some View {
        Section {
            LabeledContent {
                Toggle("Reopen Rig after a crash", isOn: Binding(
                    get: { recovery.autoRecovery == .on },
                    set: { enabled in Task { await recovery.setAutoRecovery(enabled) } }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .disabled(recovery.isChangingAutoRecovery)
            } label: {
                Text("Automatic recovery")
                Text(statusText)
            }
            if let error = recovery.autoRecoveryError {
                SettingsNotice("Automatic recovery could not be changed: \(error)", severity: .error)
            }
            LabeledContent {
                Button("Open Login Items & Extensions…") { recovery.openLoginItemsSettings() }
            } label: {
                Text("Background item")
                Text("Rig’s recovery agent appears as a background item in System Settings > General > Login Items & Extensions. It also opens Rig at login.")
            }
        }
    }

    @ViewBuilder
    private var attentionSection: some View {
        let quarantined = recovery.quarantined
        if recovery.isInSafeMode || !quarantined.isEmpty {
            Section("Turned Off After Crashes") {
                if recovery.isInSafeMode {
                    SettingsNotice("Rig is in safe mode after quitting unexpectedly several times, so no module starts on its own.", severity: .error, actionTitle: "Turn Back On") {
                        Task { await recovery.leaveSafeMode() }
                    }
                }
                ForEach(quarantined, id: \.moduleID) { summary in
                    SettingsNotice("\(recovery.moduleName(summary.moduleID)) made Rig quit \(summary.crashCount) times in this version.", severity: .error, actionTitle: "Turn Back On") {
                        Task { await recovery.turnBackOn(summary.moduleID) }
                    }
                }
            }
        }
    }

    private var crashesSection: some View {
        Section("Recent Crashes") {
            if recovery.recentCrashes.isEmpty {
                Text("No crashes recorded.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(recovery.recentCrashes) { crash in
                    LabeledContent {
                        Text(crash.kind == .crash ? String(localized: "Confidence: \(recovery.confidenceText(crash.confidence))") : recovery.kindText(crash.kind))
                            .foregroundStyle(.secondary)
                    } label: {
                        Text(recovery.moduleName(crash.module))
                        Text(crash.time.formatted(date: .abbreviated, time: .shortened) + " · " + String(localized: "build \(crash.build)"))
                    }
                }
            }
        }
    }

    private var statusText: LocalizedStringResource {
        switch recovery.autoRecovery {
        case .on:
            return "On. If Rig quits unexpectedly, it reopens within seconds and turns off a module that keeps crashing."
        case .off(let reason):
            return "\(reason) Rig works normally but stays closed after a crash."
        case .unknown:
            return "Checking…"
        }
    }

    // MARK: Export

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = DiagnosticsExporter.defaultFileName()
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        isExporting = true
        exportMessage = "Exporting…"
        let modules = DiagnosticsExporter.moduleStates(of: recovery.host)
        Task {
            do {
                try await DiagnosticsExporter.export(to: destination, moduleStates: modules)
                exportMessage = "Saved \(destination.lastPathComponent)."
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            } catch {
                exportMessage = "Export failed: \(error.localizedDescription)"
            }
            isExporting = false
        }
    }
}
