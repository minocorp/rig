import Foundation

public extension RigXPCServiceName {
    /// The RigSupervisor LaunchAgent's Mach service (§2.1).
    static let supervisor = "ai.minocorp.rig.supervisor"
    /// `Contents/Library/LaunchAgents/<this>`, for `SMAppService.agent(plistName:)`.
    static let supervisorPlist = "ai.minocorp.rig.supervisor.plist"
    /// The code signing requirement both sides check in release builds.
    static let appClientRequirement = "identifier \"\(appBundleID)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\""
}

/// Why the app is quitting on purpose (§2.2). Anything else is an unclean exit.
public enum RigSupervisorGoodbyeReason: String, Codable, Sendable, CaseIterable {
    case userQuit
    case update
    case logout
    case relaunchForPermission
}

public struct RigSupervisorQuarantine: Codable, Sendable, Equatable {
    public var moduleID: String
    public var crashCount: Int
    public var lastCrashAt: Date
    public var build: String

    public init(moduleID: String, crashCount: Int, lastCrashAt: Date, build: String) {
        self.moduleID = moduleID
        self.crashCount = crashCount
        self.lastCrashAt = lastCrashAt
        self.build = build
    }
}

public struct RigSupervisorRecovery: Codable, Sendable, Equatable {
    public var crashID: String
    /// A module ID, `core` or `unknown`.
    public var moduleID: String
    public var confidence: String
    public var exitedAt: Date
    public var relaunchedAt: Date

    public init(crashID: String, moduleID: String, confidence: String, exitedAt: Date, relaunchedAt: Date) {
        self.crashID = crashID
        self.moduleID = moduleID
        self.confidence = confidence
        self.exitedAt = exitedAt
        self.relaunchedAt = relaunchedAt
    }
}

/// The reply to `hello`: recovery state for this launch (§2.4).
public struct RigSupervisorHelloReply: Codable, Sendable, Equatable {
    /// False when the supervisor runs another build. It replies, then exits; launchd starts
    /// the bundle's current binary on the next connection (§2.1).
    public var versionMatches: Bool
    public var supervisorBuild: String
    public var quarantined: [RigSupervisorQuarantine]
    public var safeMode: Bool
    /// `repeatedCoreCrashes` or `relaunchStopped`.
    public var safeModeReason: String?
    public var lastRecovery: RigSupervisorRecovery?

    public init(
        versionMatches: Bool,
        supervisorBuild: String,
        quarantined: [RigSupervisorQuarantine] = [],
        safeMode: Bool = false,
        safeModeReason: String? = nil,
        lastRecovery: RigSupervisorRecovery? = nil
    ) {
        self.versionMatches = versionMatches
        self.supervisorBuild = supervisorBuild
        self.quarantined = quarantined
        self.safeMode = safeMode
        self.safeModeReason = safeModeReason
        self.lastRecovery = lastRecovery
    }
}

public enum RigSupervisorCoding {
    public static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    public static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}

/// RigSupervisor's XPC interface (§2.2). The app calls `hello` as soon as it launches and
/// `goodbye` right before a deliberate quit. Replies carry JSON so the interface stays
/// stable while payloads grow.
@objc public protocol RigSupervisorProtocol {
    /// `pid` and `build` (CFBundleVersion) of the calling app. Replies with
    /// `RigSupervisorHelloReply` JSON, or nil when the request was rejected.
    func hello(pid: Int32, build: String, reply: @escaping @Sendable (Data?) -> Void)
    /// `reason` is a `RigSupervisorGoodbyeReason` raw value.
    func goodbye(reason: String, reply: @escaping @Sendable (Bool) -> Void)
    /// The user turned a quarantined module back on.
    func clearQuarantine(moduleID: String, reply: @escaping @Sendable (Bool) -> Void)
    /// The user left safe mode.
    func exitSafeMode(reply: @escaping @Sendable (Bool) -> Void)
}
