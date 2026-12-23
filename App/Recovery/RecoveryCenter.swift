import AppKit
import Foundation
import Observation
import ServiceManagement
import CoreKit

/// What the UI shows about crashes and recovery (§2.4): the status item's warning dot,
/// the Control Center banner and the Recovery settings pane.
@MainActor
@Observable
final class RecoveryCenter {
    let host: ModuleHost
    @ObservationIgnored let supervisor: SupervisorClient

    private(set) var autoRecovery: AutoRecoveryStatus = .unknown
    private(set) var recentCrashes: [CrashRecord] = []
    /// The crash this launch recovered from (`--recovered <id>`).
    private(set) var recoveredCrash: CrashRecord?
    private(set) var recoveredCrashID: String?
    private(set) var autoRecoveryError: String?
    private(set) var isChangingAutoRecovery = false
    var recoveryNoticeDismissed = false

    init(host: ModuleHost, supervisor: SupervisorClient, arguments: [String] = CommandLine.arguments) {
        self.host = host
        self.supervisor = supervisor
        if let index = arguments.firstIndex(of: "--recovered"), arguments.indices.contains(index + 1) {
            recoveredCrashID = arguments[index + 1]
        }
        supervisor.setAutoRecoveryHandler { [weak self] status in
            Task { @MainActor [weak self] in
                self?.autoRecovery = status
                // The agent coming or going changes what opens Rig at login.
                self?.reconcileLoginItems()
            }
        }
    }

    /// After `host.boot()`: the hello has happened and the ledger is current.
    func didBoot() {
        autoRecovery = supervisor.autoRecovery
        reload()
        if let recoveredCrashID {
            recoveredCrash = supervisor.ledger().record(id: recoveredCrashID)
        }
        let store = host.configStore
        let wanted = SupervisorAgent.syncLaunchAtLogin(configValue: store.config.launchAtLogin)
        if wanted != store.config.launchAtLogin {
            store.setLaunchAtLogin(wanted)
        }
        reconcileLoginItems()
    }

    private func reconcileLoginItems() {
        do {
            try SupervisorAgent.reconcileLoginItems(launchAtLogin: host.configStore.config.launchAtLogin)
        } catch {
            RigLog.host.error("open at login: \(error.localizedDescription, privacy: .public)")
        }
    }

    func reload() {
        recentCrashes = Array(supervisor.ledger().records.reversed().prefix(20))
    }

    // MARK: Attention

    var quarantined: [CrashSummary] {
        host.recoveryState.quarantined.values.sorted { $0.lastCrashAt > $1.lastCrashAt }
    }

    var isInSafeMode: Bool { host.recoveryState.safeMode }

    var showsRecoveryNotice: Bool { recoveredCrashID != nil && !recoveryNoticeDismissed }

    /// The status item shows a warning dot while this is true.
    var needsAttention: Bool {
        showsRecoveryNotice || !quarantined.isEmpty || isInSafeMode
    }

    // MARK: Actions

    func turnBackOn(_ moduleID: String) async {
        await host.clearQuarantine(moduleID: moduleID)
        reload()
    }

    func leaveSafeMode() async {
        await host.exitSafeMode()
        reload()
    }

    func dismissRecoveryNotice() {
        recoveryNoticeDismissed = true
    }

    func setAutoRecovery(_ enabled: Bool) async {
        isChangingAutoRecovery = true
        autoRecoveryError = await supervisor.setAutoRecoveryEnabled(enabled)
        autoRecovery = supervisor.autoRecovery
        isChangingAutoRecovery = false
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    // MARK: Names

    func moduleName(_ id: String) -> String {
        switch id {
        case CrashCulprit.core: return "Rig"
        case CrashCulprit.unknown: return String(localized: "Unknown")
        default: return host.module(id: id)?.name ?? id
        }
    }

    func confidenceText(_ confidence: AttributionConfidence) -> String {
        switch confidence {
        case .high: return String(localized: "High")
        case .medium: return String(localized: "Medium")
        case .low: return String(localized: "Low")
        }
    }

    func kindText(_ kind: ExitKind) -> String {
        switch kind {
        case .crash: return String(localized: "Crash")
        case .jetsam: return String(localized: "Out of memory")
        case .killed: return String(localized: "Force quit")
        }
    }
}
