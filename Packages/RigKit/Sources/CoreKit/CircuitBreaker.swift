import Foundation

public final class CircuitBreaker: Sendable {
    private struct Sentinel: Codable {
        var consecutiveCrashes: Int
        var lastAttempt: Date
    }

    private let directory: URL
    private let maxCrashes: Int

    public init(maxCrashes: Int = 2) {
        self.maxCrashes = maxCrashes
        let base = ConfigStore.defaultConfigDirectory()
        self.directory = base.appendingPathComponent("sentinels", isDirectory: true)
    }

    private func sentinelURL(for moduleID: String) -> URL {
        directory.appendingPathComponent("\(moduleID).json")
    }

    public func isTripped(moduleID: String) -> Bool {
        let url = sentinelURL(for: moduleID)
        guard let data = try? Data(contentsOf: url),
              let sentinel = try? JSONDecoder().decode(Sentinel.self, from: data) else {
            return false
        }
        return sentinel.consecutiveCrashes >= maxCrashes
    }

    public func recordStartAttempt(moduleID: String) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = sentinelURL(for: moduleID)
        var count = 1
        if let data = try? Data(contentsOf: url),
           let existing = try? JSONDecoder().decode(Sentinel.self, from: data) {
            count = existing.consecutiveCrashes + 1
        }
        let sentinel = Sentinel(consecutiveCrashes: count, lastAttempt: Date())
        if let data = try? JSONEncoder().encode(sentinel) {
            try? data.write(to: url, options: .atomic)
        }
    }

    public func markStable(moduleID: String) {
        try? FileManager.default.removeItem(at: sentinelURL(for: moduleID))
    }

    public func reset(moduleID: String) {
        markStable(moduleID: moduleID)
    }
}
