import Foundation

/// `runtime/supervisor-policy.json`: what the supervisor does at login (§2.1, §13). Login
/// launch moved here from `SMAppService.mainApp`, so one mechanism starts Rig.
public struct SupervisorPolicy: Codable, Sendable, Equatable {
    /// At login the supervisor opens Rig when this is true and exits otherwise.
    public var launchAtLogin: Bool
    /// When the app last registered the supervisor agent on its own (§13).
    public var agentMigratedAt: Date?
    /// App bundles that already did that first-run registration. Registration belongs to a
    /// bundle, and the runtime folder is shared by every copy of Rig (a Debug build next to
    /// the installed one, for example), so the marker is kept per bundle path. After it,
    /// only the user's toggle registers or unregisters the agent.
    public var migratedAppPaths: [String]
    /// Whether a migration found Rig registered as a login item through
    /// `SMAppService.mainApp` (and unregistered it).
    public var migratedFromMainApp: Bool?

    public init(
        launchAtLogin: Bool = false,
        agentMigratedAt: Date? = nil,
        migratedAppPaths: [String] = [],
        migratedFromMainApp: Bool? = nil
    ) {
        self.launchAtLogin = launchAtLogin
        self.agentMigratedAt = agentMigratedAt
        self.migratedAppPaths = migratedAppPaths
        self.migratedFromMainApp = migratedFromMainApp
    }

    enum CodingKeys: String, CodingKey {
        case launchAtLogin, agentMigratedAt, migratedAppPaths, migratedFromMainApp
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        launchAtLogin = (try? c.decodeIfPresent(Bool.self, forKey: .launchAtLogin)) ?? false
        agentMigratedAt = try? c.decodeIfPresent(Date.self, forKey: .agentMigratedAt)
        migratedAppPaths = (try? c.decodeIfPresent([String].self, forKey: .migratedAppPaths)) ?? []
        migratedFromMainApp = try? c.decodeIfPresent(Bool.self, forKey: .migratedFromMainApp)
    }
}

public enum SupervisorPolicyStore {
    /// The default policy (no login launch, not migrated) when missing or unreadable.
    public static func load(_ url: URL) -> SupervisorPolicy {
        guard let data = try? Data(contentsOf: url),
              let policy = try? CrashLedgerStore.decoder.decode(SupervisorPolicy.self, from: data) else {
            return SupervisorPolicy()
        }
        return policy
    }

    public static func save(_ policy: SupervisorPolicy, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try CrashLedgerStore.encoder.encode(policy).write(to: url, options: .atomic)
    }
}
