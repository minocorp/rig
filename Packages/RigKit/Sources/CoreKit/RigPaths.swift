import Foundation

/// Where Rig keeps its files. User settings (`config.json`) can live in a folder the user
/// picks, but runtime state (effects journal, diagnostics, crash ledger, supervisor policy)
/// always lives in the local `~/Library/Application Support/Rig/runtime/` so it never
/// syncs between Macs (§7, K12).
public struct RigPaths: Sendable, Equatable {
    public let applicationSupport: URL

    public init(applicationSupport: URL) {
        self.applicationSupport = applicationSupport
    }

    public static var standard: RigPaths {
        RigPaths(applicationSupport: defaultApplicationSupport())
    }

    public static func defaultApplicationSupport() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Rig", isDirectory: true)
    }

    public var runtime: URL { applicationSupport.appendingPathComponent("runtime", isDirectory: true) }
    public var diagnostics: URL { runtime.appendingPathComponent("diagnostics", isDirectory: true) }
    public var effectsJournal: URL { runtime.appendingPathComponent("effects.json") }
    public var hangLog: URL { diagnostics.appendingPathComponent("hangs.jsonl") }
    public var inputLog: URL { diagnostics.appendingPathComponent("input.jsonl") }
    public var crashLedger: URL { runtime.appendingPathComponent("crash-ledger.json") }
    public var supervisorPolicy: URL { runtime.appendingPathComponent("supervisor-policy.json") }

    /// The pre-2.3 CircuitBreaker directory. Only used to delete it (§13).
    public func legacySentinels(in configDirectory: URL) -> URL {
        configDirectory.appendingPathComponent("sentinels", isDirectory: true)
    }
}
