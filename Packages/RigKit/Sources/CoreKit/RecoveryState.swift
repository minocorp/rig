import Foundation

/// A module the crash ledger blames for crashing Rig (§2.4).
public struct CrashSummary: Codable, Sendable, Equatable {
    public let moduleID: String
    public let crashCount: Int
    public let lastCrashAt: Date
    public let build: String
    public let detail: String?

    public init(moduleID: String, crashCount: Int, lastCrashAt: Date, build: String, detail: String? = nil) {
        self.moduleID = moduleID
        self.crashCount = crashCount
        self.lastCrashAt = lastCrashAt
        self.build = build
        self.detail = detail
    }
}

/// Whether something will relaunch Rig after a crash (§2.1).
public enum AutoRecoveryStatus: Sendable, Equatable {
    /// The supervisor agent is registered and answered.
    case on
    /// The supervisor is not registered (`SMAppService` status `notFound` or
    /// `notRegistered`), was turned off in Login Items, or did not answer. Settings shows
    /// "automatic recovery off" with a button to turn it on.
    case off(reason: String)
    /// Nothing reports a status; this build has no supervisor.
    case unknown
}

/// What the supervisor tells the app at launch: modules to keep off, whether to start
/// in safe mode (no module starts automatically), and whether auto-recovery is active.
public struct RecoveryState: Sendable, Equatable {
    public var quarantined: [String: CrashSummary]
    public var safeMode: Bool
    /// Short description of the last automatic recovery, for the banner.
    public var lastRecovery: String?
    public var autoRecovery: AutoRecoveryStatus

    public init(
        quarantined: [String: CrashSummary] = [:],
        safeMode: Bool = false,
        lastRecovery: String? = nil,
        autoRecovery: AutoRecoveryStatus = .unknown
    ) {
        self.quarantined = quarantined
        self.safeMode = safeMode
        self.lastRecovery = lastRecovery
        self.autoRecovery = autoRecovery
    }

    public static let none = RecoveryState()
}

/// The seam for the future RigSupervisor client (§2.4). ModuleHost asks it once at boot
/// and again when the user releases a module from quarantine or leaves safe mode.
public protocol RecoveryStateProvider: Sendable {
    func loadRecoveryState() async -> RecoveryState
    /// The user chose "turn on again" for a quarantined module.
    func clearQuarantine(moduleID: String) async
    /// The user left safe mode.
    func exitSafeMode() async
}

/// Used until the supervisor exists: nothing is quarantined, safe mode is off and the
/// auto-recovery status is unknown.
public struct NoRecoveryStateProvider: RecoveryStateProvider {
    public init() {}
    public func loadRecoveryState() async -> RecoveryState { .none }
    public func clearQuarantine(moduleID: String) async {}
    public func exitSafeMode() async {}
}
