import Foundation
import Synchronization
import Testing
@testable import CoreKit

protocol EchoService: AnyObject {
    func echo(_ value: Int, reply: @escaping @Sendable (Int) -> Void)
}

/// What a fake remote does with one call.
enum FakeBehavior: Sendable {
    case reply
    case replyTwiceThenError
    case never
    case interrupt
    case invalidate
    case slowReply(Duration)
}

final class FakeConnection: XPCConnectionHandle, @unchecked Sendable {
    let id: Int
    let script: @Sendable (Int) -> FakeBehavior
    private let lock = NSLock()
    private var invalidation: (@Sendable () -> Void)?
    private(set) var resumed = false
    private(set) var invalidated = false

    init(id: Int, script: @escaping @Sendable (Int) -> FakeBehavior) {
        self.id = id
        self.script = script
    }

    func setHandlers(invalidation: @escaping @Sendable () -> Void, interruption: @escaping @Sendable () -> Void) {
        lock.withLock { self.invalidation = invalidation }
    }

    func resume() { lock.withLock { resumed = true } }

    func invalidate() {
        let handler = lock.withLock { () -> (@Sendable () -> Void)? in
            invalidated = true
            return invalidation
        }
        handler?()
    }

    /// Fires the invalidation handler as XPC would, possibly late.
    func fireInvalidation() {
        lock.withLock { invalidation }?()
    }

    func remoteProxy(errorHandler: @escaping @Sendable (any Error) -> Void) -> Any? {
        FakeProxy(script: script, errorHandler: errorHandler)
    }
}

final class FakeProxy: EchoService, @unchecked Sendable {
    let script: @Sendable (Int) -> FakeBehavior
    let errorHandler: @Sendable (any Error) -> Void

    init(script: @escaping @Sendable (Int) -> FakeBehavior, errorHandler: @escaping @Sendable (any Error) -> Void) {
        self.script = script
        self.errorHandler = errorHandler
    }

    func echo(_ value: Int, reply: @escaping @Sendable (Int) -> Void) {
        switch script(value) {
        case .reply:
            reply(value)
        case .replyTwiceThenError:
            reply(value)
            reply(value + 1)
            errorHandler(CocoaError(.xpcConnectionInterrupted))
        case .never:
            break
        case .interrupt:
            errorHandler(CocoaError(.xpcConnectionInterrupted))
        case .invalidate:
            errorHandler(CocoaError(.xpcConnectionInvalid))
        case .slowReply(let delay):
            Task {
                try? await Task.sleep(for: delay)
                reply(value)
            }
        }
    }
}

/// Counts remote invocations and records the connections a client made.
final class FakeRemote: Sendable {
    let calls = Mutex<[Int]>([])
    let connections = Mutex<[FakeConnection]>([])
    let behavior: @Sendable (_ attempt: Int, _ value: Int) -> FakeBehavior

    init(_ behavior: @escaping @Sendable (_ attempt: Int, _ value: Int) -> FakeBehavior) {
        self.behavior = behavior
    }

    func makeClient(
        timeout: Duration = .milliseconds(200),
        backoff: XPCBackoff = .standard,
        onConnectionReset: (@Sendable () -> Void)? = nil
    ) -> XPCClient<any EchoService> {
        XPCClient<any EchoService>(name: "test", defaultTimeout: timeout, backoff: backoff, onConnectionReset: onConnectionReset) { [self] in
            let id = self.connections.withLock { $0.count }
            let connection = FakeConnection(id: id) { value in
                let attempt = self.calls.withLock { calls -> Int in
                    calls.append(value)
                    return calls.count
                }
                return self.behavior(attempt, value)
            }
            self.connections.withLock { $0.append(connection) }
            return connection
        }
    }

    var callCount: Int { calls.withLock { $0.count } }
    var connectionCount: Int { connections.withLock { $0.count } }
    func connection(_ index: Int) -> FakeConnection { connections.withLock { $0[index] } }
}

func echo(_ client: XPCClient<any EchoService>, _ value: Int, key: String = "echo", policy: XPCCallPolicy = .shareInFlight) async throws -> Int {
    try await client.call(key, policy: policy) { (proxy: any EchoService, reply: @escaping @Sendable (Int) -> Void) in
        proxy.echo(value, reply: reply)
    }
}

@Suite("XPCClient")
struct XPCClientTests {
    @Test func aDoubleReplyResumesOnlyOnce() async throws {
        let remote = FakeRemote { _, _ in .replyTwiceThenError }
        let client = remote.makeClient()
        #expect(try await echo(client, 7) == 7)
        #expect(client.health == .ok)
    }

    @Test func aSilentRemoteTimesOut() async {
        let remote = FakeRemote { _, _ in .never }
        let client = remote.makeClient(timeout: .milliseconds(50))
        await #expect(throws: XPCCallError.timedOut) { try await echo(client, 1) }
    }

    @Test func interruptionKeepsTheConnectionAndRetriesOnce() async throws {
        let remote = FakeRemote { attempt, _ in attempt == 1 ? .interrupt : .reply }
        let client = remote.makeClient()
        #expect(try await echo(client, 3) == 3)
        #expect(remote.callCount == 2)
        #expect(remote.connectionCount == 1)
    }

    @Test func aSecondInterruptionFails() async {
        let remote = FakeRemote { _, _ in .interrupt }
        let client = remote.makeClient()
        await #expect(throws: XPCCallError.interrupted) { try await echo(client, 3) }
        #expect(remote.callCount == 2)
    }

    @Test func aLateInvalidationOfAnOldConnectionKeepsTheNewOne() async throws {
        let remote = FakeRemote { attempt, _ in attempt == 2 ? .invalidate : .reply }
        let client = remote.makeClient()
        // Connection 0 answers the first call.
        #expect(try await echo(client, 1) == 1)
        // The second call sees connection 0 invalidated, drops it and retries on connection 1.
        #expect(try await echo(client, 2) == 2)
        #expect(remote.connectionCount == 2)
        // Connection 0's invalidation handler fires late. It must not clear connection 1.
        remote.connection(0).fireInvalidation()
        #expect(try await echo(client, 3) == 3)
        #expect(remote.connectionCount == 2)
        // Connection 1's own invalidation does clear it.
        remote.connection(1).fireInvalidation()
        #expect(try await echo(client, 4) == 4)
        #expect(remote.connectionCount == 3)
    }

    @Test func onlyARemoteResetOfTheLiveConnectionIsReported() async throws {
        let remote = FakeRemote { _, _ in .reply }
        let resets = Counter()
        let client = remote.makeClient(onConnectionReset: { resets.bump() })
        _ = try await echo(client, 1)
        remote.connection(0).fireInvalidation()
        #expect(resets.count == 1)
        // A late second invalidation of the same, already dropped connection is not.
        remote.connection(0).fireInvalidation()
        #expect(resets.count == 1)
        // Neither is our own invalidate().
        _ = try await echo(client, 2)
        client.invalidate()
        #expect(resets.count == 1)
        #expect(remote.connection(1).invalidated)
    }

    @Test func callsWithTheSameKeyShareTheCallInFlight() async throws {
        let remote = FakeRemote { _, _ in .slowReply(.milliseconds(80)) }
        let client = remote.makeClient()
        async let first = echo(client, 5)
        try await Task.sleep(for: .milliseconds(10))
        async let second = echo(client, 6)
        let results = try await [first, second]
        #expect(results == [5, 5])
        #expect(remote.callCount == 1)
    }

    @Test func latestWinsReplacesTheQueuedCall() async throws {
        let remote = FakeRemote { _, _ in .slowReply(.milliseconds(80)) }
        let client = remote.makeClient()
        async let first = echo(client, 1, key: "set", policy: .latestWins)
        try await Task.sleep(for: .milliseconds(10))
        async let second = Result { try await echo(client, 2, key: "set", policy: .latestWins) }
        try await Task.sleep(for: .milliseconds(10))
        async let third = echo(client, 3, key: "set", policy: .latestWins)
        #expect(try await first == 1)
        #expect(try await third == 3)
        let secondResult = await second
        #expect(throws: XPCCallError.superseded) { try secondResult.get() }
        #expect(remote.calls.withLock { $0 } == [1, 3])
    }

    @Test func repeatedFailuresDegradeAndBackOff() async {
        let remote = FakeRemote { _, _ in .never }
        let client = remote.makeClient(timeout: .milliseconds(20), backoff: XPCBackoff(threshold: 3, base: .seconds(5), max: .seconds(5)))
        for value in 0..<3 {
            await #expect(throws: XPCCallError.timedOut) { try await echo(client, value) }
        }
        if case .degraded = client.health {} else {
            Issue.record("expected degraded health, got \(client.health)")
        }
        let before = remote.callCount
        await #expect(throws: XPCCallError.backingOff) { try await echo(client, 9) }
        #expect(remote.callCount == before)
        // Two timeouts in a row also drop the connection so the next call starts fresh.
        #expect(remote.connectionCount >= 2)
    }
}

extension Result where Failure == any Error {
    init(catching body: () async throws -> Success) async {
        do { self = .success(try await body()) } catch { self = .failure(error) }
    }
}
