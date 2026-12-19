import Foundation
import Synchronization

/// The parts of an XPC connection that `XPCClient` uses. `NSXPCConnectionHandle` adapts
/// `NSXPCConnection`; tests use fakes to drive replies, errors and invalidation order.
public protocol XPCConnectionHandle: AnyObject, Sendable {
    /// Called once, before `resume()`.
    func setHandlers(invalidation: @escaping @Sendable () -> Void, interruption: @escaping @Sendable () -> Void)
    func resume()
    func invalidate()
    /// The remote proxy. `errorHandler` runs when the message cannot be delivered or the
    /// connection fails before the reply.
    func remoteProxy(errorHandler: @escaping @Sendable (any Error) -> Void) -> Any?
}

public final class NSXPCConnectionHandle: XPCConnectionHandle, @unchecked Sendable {
    public let connection: NSXPCConnection

    public init(_ connection: NSXPCConnection) {
        self.connection = connection
    }

    public func setHandlers(invalidation: @escaping @Sendable () -> Void, interruption: @escaping @Sendable () -> Void) {
        connection.invalidationHandler = invalidation
        connection.interruptionHandler = interruption
    }

    public func resume() {
        connection.resume()
    }

    public func invalidate() {
        connection.invalidate()
    }

    public func remoteProxy(errorHandler: @escaping @Sendable (any Error) -> Void) -> Any? {
        connection.remoteObjectProxyWithErrorHandler(errorHandler)
    }
}

public enum XPCCallError: Error, Sendable, Equatable, CustomStringConvertible {
    case timedOut
    case interrupted
    case invalidated
    case noProxy
    /// Failing fast while backing off after repeated failures.
    case backingOff
    /// A newer call with the same key replaced this one before it ran (`.latestWins`).
    case superseded
    case remote(String)

    public var description: String {
        switch self {
        case .timedOut: return "timed out"
        case .interrupted: return "connection interrupted"
        case .invalidated: return "connection invalidated"
        case .noProxy: return "no remote proxy"
        case .backingOff: return "backing off after repeated failures"
        case .superseded: return "superseded by a newer call"
        case .remote(let message): return message
        }
    }

    static func from(_ error: any Error) -> XPCCallError {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            if ns.code == CocoaError.Code.xpcConnectionInterrupted.rawValue { return .interrupted }
            if ns.code == CocoaError.Code.xpcConnectionInvalid.rawValue { return .invalidated }
        }
        return .remote(ns.localizedDescription)
    }
}

public enum XPCHealth: Sendable, Equatable {
    case ok
    case degraded(String)
}

/// How calls that share a key behave while one of them is in flight (§6.2: one call of a
/// kind at a time, so samples cannot pile up (A4) and DDC enumeration cannot storm (D5)).
public enum XPCCallPolicy: Sendable {
    /// Later callers wait for the running call and share its result. For reads.
    case shareInFlight
    /// Later callers queue behind the running call; a newer one replaces any queued one,
    /// whose callers get `.superseded`. For writes where only the last value matters.
    case latestWins
    /// No limit.
    case unlimited
}

public struct XPCBackoff: Sendable, Equatable {
    /// Consecutive failures before calls fail fast.
    public var threshold: Int
    public var base: Duration
    public var max: Duration

    public init(threshold: Int = 3, base: Duration = .milliseconds(500), max: Duration = .seconds(30)) {
        self.threshold = threshold
        self.base = base
        self.max = max
    }

    public static let standard = XPCBackoff()

    func delay(forFailures failures: Int) -> Duration {
        let exponent = Swift.max(0, Swift.min(failures - threshold, 16))
        let delay = base * (1 << exponent)
        return Swift.min(delay, max)
    }
}

/// A connection to a worker, the helper or the supervisor (§6.2).
///
/// - Invalidation clears the cached connection only when it is the connection that fired
///   (A5, D9): a late invalidation of an old connection cannot drop a newer one.
/// - Interruption keeps the connection; the failed call is retried once.
/// - Every call has a timeout (3 s by default). Reply, error handler and timeout race
///   through a `OnceContinuation`, so a double reply cannot trap.
/// - Calls with the same key follow an `XPCCallPolicy`.
/// - Consecutive failures mark the client degraded and then back off; callers should take
///   their fallback path when a call throws.
public final class XPCClient<Proxy>: Sendable {
    public typealias Factory = @Sendable () -> any XPCConnectionHandle
    typealias Waiter = OnceContinuation<Result<any Sendable, XPCCallError>, Never>
    typealias Operation = @Sendable () async -> Result<any Sendable, XPCCallError>

    private struct Flight {
        var waiters: [Waiter]
        var queued: Queued?
    }

    private struct Queued {
        var operation: Operation
        var waiters: [Waiter]
    }

    private struct State {
        var handle: (any XPCConnectionHandle)?
        var handleID: UInt64 = 0
        var nextHandleID: UInt64 = 0
        var connectionsMade = 0
        var consecutiveFailures = 0
        var consecutiveTimeouts = 0
        var backoffUntil: ContinuousClock.Instant?
        var health: XPCHealth = .ok
        var flights: [String: Flight] = [:]
    }

    public let name: String
    public let defaultTimeout: Duration
    private let backoff: XPCBackoff
    private let factory: Factory
    private let onHealthChange: (@Sendable (XPCHealth) -> Void)?
    private let onConnectionReset: (@Sendable () -> Void)?
    private let state = Mutex(State())
    private let timerQueue: DispatchQueue

    public init(
        name: String,
        defaultTimeout: Duration = .seconds(3),
        backoff: XPCBackoff = .standard,
        onHealthChange: (@Sendable (XPCHealth) -> Void)? = nil,
        onConnectionReset: (@Sendable () -> Void)? = nil,
        factory: @escaping Factory
    ) {
        self.name = name
        self.defaultTimeout = defaultTimeout
        self.backoff = backoff
        self.factory = factory
        self.onHealthChange = onHealthChange
        self.onConnectionReset = onConnectionReset
        self.timerQueue = DispatchQueue(label: RigQueueLabel.core("xpc.\(name)"), qos: .utility)
    }

    /// A client for a Mach service (the helper, the supervisor). `onConnectionReset` runs
    /// when the live connection is interrupted or invalidated by the other side, so state
    /// the remote keeps per connection (a sleep hold, for example) can be re-asserted.
    public convenience init(
        machServiceName: String,
        options: NSXPCConnection.Options = [],
        defaultTimeout: Duration = .seconds(3),
        onHealthChange: (@Sendable (XPCHealth) -> Void)? = nil,
        onConnectionReset: (@Sendable () -> Void)? = nil,
        interface: @escaping @Sendable () -> NSXPCInterface
    ) {
        self.init(name: machServiceName, defaultTimeout: defaultTimeout, onHealthChange: onHealthChange, onConnectionReset: onConnectionReset) {
            let connection = NSXPCConnection(machServiceName: machServiceName, options: options)
            connection.remoteObjectInterface = interface()
            return NSXPCConnectionHandle(connection)
        }
    }

    /// A client for an XPC service bundled in the app (the workers).
    public convenience init(
        serviceName: String,
        defaultTimeout: Duration = .seconds(3),
        onHealthChange: (@Sendable (XPCHealth) -> Void)? = nil,
        interface: @escaping @Sendable () -> NSXPCInterface
    ) {
        self.init(name: serviceName, defaultTimeout: defaultTimeout, onHealthChange: onHealthChange) {
            let connection = NSXPCConnection(serviceName: serviceName)
            connection.remoteObjectInterface = interface()
            return NSXPCConnectionHandle(connection)
        }
    }

    deinit {
        let handle = state.withLock { $0.handle }
        handle?.invalidate()
    }

    public var health: XPCHealth {
        state.withLock { $0.health }
    }

    /// How many connections this client has created (for tests and diagnostics).
    public var connectionsMade: Int {
        state.withLock { $0.connectionsMade }
    }

    /// Calls the remote side. `body` gets the proxy and a reply callback; call the reply
    /// from the remote method's reply block. Throws `XPCCallError`.
    public func call<T: Sendable>(
        _ key: String,
        timeout: Duration? = nil,
        policy: XPCCallPolicy = .shareInFlight,
        retryOnInterruption: Bool = true,
        _ body: @escaping @Sendable (Proxy, @escaping @Sendable (T) -> Void) -> Void
    ) async throws -> T {
        #if DEBUG
        assert(!InputHandlerContext.isActive, "XPCClient used inside an input handler")
        #endif
        let timeout = timeout ?? defaultTimeout
        let operation: Operation = { [self] in
            await self.performWithRetry(timeout: timeout, retry: retryOnInterruption, body).map { $0 as any Sendable }
        }
        let result: Result<any Sendable, XPCCallError>
        switch policy {
        case .unlimited:
            result = await operation()
        case .shareInFlight, .latestWins:
            result = await enqueue(key: key, policy: policy, operation: operation)
        }
        switch result {
        case .success(let value):
            guard let typed = value as? T else {
                throw XPCCallError.remote("\(name): reply type mismatch for \(key)")
            }
            return typed
        case .failure(let error):
            throw error
        }
    }

    /// Drops the current connection. The next call makes a new one.
    public func invalidate() {
        let handle = state.withLock { s -> (any XPCConnectionHandle)? in
            let current = s.handle
            s.handle = nil
            return current
        }
        handle?.invalidate()
    }

    // MARK: - In-flight policy

    private func enqueue(key: String, policy: XPCCallPolicy, operation: @escaping Operation) async -> Result<any Sendable, XPCCallError> {
        await withCheckedContinuation { (continuation: CheckedContinuation<Result<any Sendable, XPCCallError>, Never>) in
            let waiter = Waiter(continuation)
            let (startNow, superseded) = state.withLock { s -> (Bool, [Waiter]) in
                guard var flight = s.flights[key] else {
                    s.flights[key] = Flight(waiters: [waiter], queued: nil)
                    return (true, [])
                }
                var superseded: [Waiter] = []
                switch policy {
                case .shareInFlight, .unlimited:
                    flight.waiters.append(waiter)
                case .latestWins:
                    superseded = flight.queued?.waiters ?? []
                    flight.queued = Queued(operation: operation, waiters: [waiter])
                }
                s.flights[key] = flight
                return (false, superseded)
            }
            for old in superseded {
                old.resume(returning: .failure(.superseded))
            }
            if startNow {
                Task { await self.drive(key: key, first: operation) }
            }
        }
    }

    private func drive(key: String, first: @escaping Operation) async {
        var operation = first
        while true {
            let result = await operation()
            let (waiters, next) = state.withLock { s -> ([Waiter], Queued?) in
                guard let flight = s.flights[key] else { return ([], nil) }
                if let queued = flight.queued {
                    s.flights[key] = Flight(waiters: queued.waiters, queued: nil)
                    return (flight.waiters, queued)
                }
                s.flights[key] = nil
                return (flight.waiters, nil)
            }
            for waiter in waiters {
                waiter.resume(returning: result)
            }
            guard let next else { return }
            operation = next.operation
        }
    }

    // MARK: - Calls

    private func performWithRetry<T: Sendable>(
        timeout: Duration,
        retry: Bool,
        _ body: @escaping @Sendable (Proxy, @escaping @Sendable (T) -> Void) -> Void
    ) async -> Result<T, XPCCallError> {
        let backingOff = state.withLock { s -> Bool in
            guard let until = s.backoffUntil else { return false }
            return ContinuousClock.now < until
        }
        if backingOff {
            return .failure(.backingOff)
        }
        var attempt = 0
        while true {
            let (handle, handleID) = currentHandle()
            let result: Result<T, XPCCallError> = await performOnce(handle: handle, timeout: timeout, body)
            switch result {
            case .success:
                recordSuccess()
                return result
            case .failure(let error):
                if error == .invalidated {
                    dropHandle(id: handleID, invalidate: false)
                }
                if retry, attempt == 0, error == .interrupted || error == .invalidated {
                    attempt += 1
                    RigLog.xpc.info("\(self.name, privacy: .public): \(error.description, privacy: .public), retrying once")
                    continue
                }
                recordFailure(error, handleID: handleID)
                return result
            }
        }
    }

    private func performOnce<T: Sendable>(
        handle: any XPCConnectionHandle,
        timeout: Duration,
        _ body: @escaping @Sendable (Proxy, @escaping @Sendable (T) -> Void) -> Void
    ) async -> Result<T, XPCCallError> {
        await withCheckedContinuation { (continuation: CheckedContinuation<Result<T, XPCCallError>, Never>) in
            let once = OnceContinuation(continuation)
            let proxy = handle.remoteProxy { error in
                once.resume(returning: .failure(XPCCallError.from(error)))
            }
            guard let typed = proxy as? Proxy else {
                once.resume(returning: .failure(.noProxy))
                return
            }
            let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
            timerQueue.asyncAfter(deadline: .now() + seconds) {
                once.resume(returning: .failure(.timedOut))
            }
            body(typed) { value in
                once.resume(returning: .success(value))
            }
        }
    }

    private func currentHandle() -> (any XPCConnectionHandle, UInt64) {
        if let existing = state.withLock({ s -> (any XPCConnectionHandle, UInt64)? in
            s.handle.map { ($0, s.handleID) }
        }) {
            return existing
        }
        let id = state.withLock { s -> UInt64 in
            s.nextHandleID += 1
            return s.nextHandleID
        }
        let created = factory()
        created.setHandlers(
            invalidation: { [weak self] in self?.handleInvalidated(id: id) },
            interruption: { [weak self] in
                guard let self else { return }
                RigLog.xpc.info("\(self.name, privacy: .public): connection interrupted")
                let isCurrent = self.state.withLock { $0.handleID == id && $0.handle != nil }
                if isCurrent {
                    self.onConnectionReset?()
                }
            }
        )
        let winner = state.withLock { s -> (any XPCConnectionHandle, UInt64, Bool) in
            if let existing = s.handle {
                return (existing, s.handleID, false)
            }
            s.handle = created
            s.handleID = id
            s.connectionsMade += 1
            return (created, id, true)
        }
        if winner.2 {
            created.resume()
        }
        return (winner.0, winner.1)
    }

    /// Clears the cached connection only if it is the one with `id`. An explicit
    /// `invalidate()` clears the cache first, so it does not count as a reset.
    private func handleInvalidated(id: UInt64) {
        let wasCurrent = state.withLock { s -> Bool in
            guard s.handleID == id, s.handle != nil else { return false }
            s.handle = nil
            return true
        }
        if wasCurrent {
            onConnectionReset?()
        }
    }

    private func dropHandle(id: UInt64, invalidate: Bool) {
        let dropped = state.withLock { s -> (any XPCConnectionHandle)? in
            guard s.handleID == id, let handle = s.handle else { return nil }
            s.handle = nil
            return handle
        }
        if invalidate {
            dropped?.invalidate()
        }
    }

    private func recordSuccess() {
        let changed = state.withLock { s -> XPCHealth? in
            s.consecutiveFailures = 0
            s.consecutiveTimeouts = 0
            s.backoffUntil = nil
            guard s.health != .ok else { return nil }
            s.health = .ok
            return .ok
        }
        if let changed {
            RigLog.xpc.info("\(self.name, privacy: .public): healthy again")
            onHealthChange?(changed)
        }
    }

    private func recordFailure(_ error: XPCCallError, handleID: UInt64) {
        guard error != .superseded, error != .backingOff else { return }
        let backoff = backoff
        let (changed, dropTimedOutConnection) = state.withLock { s -> (XPCHealth?, Bool) in
            s.consecutiveFailures += 1
            var drop = false
            if error == .timedOut {
                s.consecutiveTimeouts += 1
                // A worker that stopped answering: start over with a fresh connection.
                drop = s.consecutiveTimeouts >= 2
            } else {
                s.consecutiveTimeouts = 0
            }
            if s.consecutiveFailures >= backoff.threshold {
                s.backoffUntil = ContinuousClock.now + backoff.delay(forFailures: s.consecutiveFailures)
            }
            guard s.consecutiveFailures >= 2 else { return (nil, drop) }
            let next = XPCHealth.degraded("\(s.consecutiveFailures) failed calls, last: \(error.description)")
            guard s.health != next else { return (nil, drop) }
            let wasOK = s.health == .ok
            s.health = next
            return (wasOK ? next : nil, drop)
        }
        RigLog.xpc.error("\(self.name, privacy: .public): call failed: \(error.description, privacy: .public)")
        if dropTimedOutConnection {
            dropHandle(id: handleID, invalidate: true)
        }
        if let changed {
            onHealthChange?(changed)
        }
    }
}
