import Foundation

public final class CircuitBreaker: @unchecked Sendable {
    private let sentinelDirectory: URL
    private let maxCrashes: Int
    private let lock = NSLock()

    public init(baseDirectory: URL = ConfigStore.defaultConfigDirectory(), maxCrashes: Int = 2) {
        self.sentinelDirectory = baseDirectory.appendingPathComponent("sentinels", isDirectory: true)
        self.maxCrashes = maxCrashes
        try? FileManager.default.createDirectory(at: sentinelDirectory, withIntermediateDirectories: true)
    }

    private func sentinelURL(for moduleID: String) -> URL {
        sentinelDirectory.appendingPathComponent("\(moduleID).crashcount")
    }

    public func isTripped(moduleID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return readCount(moduleID: moduleID) >= maxCrashes
    }

    public func recordStartAttempt(moduleID: String) {
        lock.lock()
        defer { lock.unlock() }
        let next = readCount(moduleID: moduleID) + 1
        try? "\(next)".write(to: sentinelURL(for: moduleID), atomically: true, encoding: .utf8)
    }

    public func markStable(moduleID: String) {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: sentinelURL(for: moduleID))
    }

    public func reset(moduleID: String) {
        markStable(moduleID: moduleID)
    }

    private func readCount(moduleID: String) -> Int {
        guard let str = try? String(contentsOf: sentinelURL(for: moduleID), encoding: .utf8),
              let val = Int(str.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return 0
        }
        return val
    }
}
