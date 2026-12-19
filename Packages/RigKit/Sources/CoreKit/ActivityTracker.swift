import Foundation
import Synchronization

/// What the main thread is running right now, for hang attribution (§3.2, §10.3).
///
/// Runtime-wrapped callbacks (timers, observers, file watches, hotkeys) record
/// (module, label, start) here when they begin and restore the previous value when they
/// end. The main-thread watchdog reads it when the main thread stops answering.
public struct Activity: Sendable, Equatable {
    public let moduleID: String
    public let label: String
    public let startedAtUptimeNanos: UInt64

    public init(moduleID: String, label: String, startedAtUptimeNanos: UInt64) {
        self.moduleID = moduleID
        self.label = label
        self.startedAtUptimeNanos = startedAtUptimeNanos
    }
}

public final class ActivityTracker: Sendable {
    /// The tracker for the main thread.
    public static let main = ActivityTracker()

    private let current = Mutex<Activity?>(nil)

    public init() {}

    /// Records the start of a callback and returns what it replaced, for `end(restoring:)`.
    @discardableResult
    public func begin(moduleID: String, label: String) -> Activity? {
        let next = Activity(
            moduleID: moduleID,
            label: label,
            startedAtUptimeNanos: DispatchTime.now().uptimeNanoseconds
        )
        return current.withLock { value -> Activity? in
            let previous = value
            value = next
            return previous
        }
    }

    public func end(restoring previous: Activity?) {
        current.withLock { $0 = previous }
    }

    public var snapshot: Activity? {
        current.withLock { $0 }
    }

    /// Runs `body` with the activity recorded.
    public func run<T>(moduleID: String, label: String, _ body: () throws -> T) rethrows -> T {
        let previous = begin(moduleID: moduleID, label: label)
        defer { end(restoring: previous) }
        return try body()
    }
}
