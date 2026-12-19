import AppKit

/// Safe lookups over running applications (§6.3).
///
/// `NSWorkspace.runningApplications` can contain several entries with pid -1 (apps that
/// are launching or already gone). Building a dictionary with
/// `Dictionary(uniqueKeysWithValues:)` over it traps; that was the 2.0–2.2 crash (A0, W1).
/// These helpers skip pids that are not positive and keep the first entry for a pid.
public enum RunningApps {
    /// Running apps keyed by pid. pid <= 0 is skipped; for a duplicate pid the first wins.
    public static func byPID(
        _ apps: [NSRunningApplication] = NSWorkspace.shared.runningApplications
    ) -> [pid_t: NSRunningApplication] {
        index(apps, pid: { $0.processIdentifier })
    }

    /// Generic form of `byPID` for values derived from running apps (icons, names).
    public static func index<S: Sequence>(
        _ items: S,
        pid: (S.Element) -> pid_t
    ) -> [pid_t: S.Element] {
        var result: [pid_t: S.Element] = [:]
        for item in items {
            let key = pid(item)
            guard key > 0, result[key] == nil else { continue }
            result[key] = item
        }
        return result
    }

    /// Maps running apps to values, skipping nil values, pid <= 0 and duplicate pids.
    public static func map<V>(
        _ apps: [NSRunningApplication] = NSWorkspace.shared.runningApplications,
        _ transform: (NSRunningApplication) -> V?
    ) -> [pid_t: V] {
        var result: [pid_t: V] = [:]
        for app in apps {
            let key = app.processIdentifier
            guard key > 0, result[key] == nil, let value = transform(app) else { continue }
            result[key] = value
        }
        return result
    }
}

public extension Dictionary {
    /// Builds a dictionary from pairs without trapping on duplicate keys: the first pair wins.
    /// Use this instead of `Dictionary(uniqueKeysWithValues:)`, which lint forbids (§11.1).
    init<S: Sequence>(firstWins pairs: S) where S.Element == (Key, Value) {
        self.init(pairs, uniquingKeysWith: { first, _ in first })
    }
}
