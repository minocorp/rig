import Foundation
import Synchronization

/// A continuation that can be resumed from several racing callbacks; only the first
/// resume wins and later ones are ignored (they return false). Use it wherever a reply,
/// an error handler and a timeout race to finish the same await (D9): resuming a plain
/// CheckedContinuation twice traps.
public final class OnceContinuation<T: Sendable, Failure: Error>: Sendable {
    private let slot: Mutex<CheckedContinuation<T, Failure>?>

    public init(_ continuation: CheckedContinuation<T, Failure>) {
        self.slot = Mutex(continuation)
    }

    @discardableResult
    public func resume(with result: Result<T, Failure>) -> Bool {
        let taken = slot.withLock { value -> CheckedContinuation<T, Failure>? in
            let current = value
            value = nil
            return current
        }
        guard let taken else { return false }
        taken.resume(with: result)
        return true
    }

    @discardableResult
    public func resume(returning value: T) -> Bool {
        resume(with: .success(value))
    }

    @discardableResult
    public func resume(throwing error: Failure) -> Bool {
        resume(with: .failure(error))
    }

    public var isResumed: Bool {
        slot.withLock { $0 == nil }
    }
}

public struct TimeoutError: Error, Sendable, Equatable, CustomStringConvertible {
    public let duration: Duration

    public init(_ duration: Duration) {
        self.duration = duration
    }

    public var description: String { "timed out after \(duration)" }
}

/// Runs `operation` in its own task and returns its result, or throws `TimeoutError`.
///
/// Unlike a task group, this does not wait for a hung operation: on timeout the operation
/// is cancelled and abandoned, and its late result is dropped. That is what start/stop
/// timeouts (§3.3) and XPC call timeouts (§6.2) need.
public func withTimeout<T: Sendable>(
    _ duration: Duration,
    _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, any Error>) in
        let once = OnceContinuation(continuation)
        let work = Task {
            do {
                once.resume(returning: try await operation())
            } catch {
                once.resume(throwing: error)
            }
        }
        Task {
            try? await Task.sleep(for: duration)
            if once.resume(throwing: TimeoutError(duration)) {
                work.cancel()
            }
        }
    }
}
