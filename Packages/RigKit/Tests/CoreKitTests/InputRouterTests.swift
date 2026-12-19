import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import CoreKit

// MARK: - Pure lane state machine

@Suite("Input lane state machine")
struct LaneMachineTests {
    @Test func startsWhenAHandlerArrivesAndStopsWhenTheLastLeaves() {
        var machine = LaneMachine()
        let r1 = machine.handle(.configure(hasHandlers: true, permitted: true), now: 0)
        #expect(r1 == [.createTap])
        let r2 = machine.handle(.tapCreated, now: 0)
        #expect(r2 == [])
        #expect(machine.publicState(wallClockOffset: 0) == .running)
        let r3 = machine.handle(.configure(hasHandlers: false, permitted: true), now: 1)
        #expect(r3 == [.destroyTap, .notifyReset])
        #expect(machine.publicState(wallClockOffset: 0) == .off)
    }

    @Test func aSingleDisableReenablesAndResetsHandlers() {
        var machine = running()
        let r4 = machine.handle(.tapDisabled, now: 10)
        #expect(r4 == [.reenableTap, .notifyReset])
        #expect(machine.publicState(wallClockOffset: 0) == .running)
    }

    @Test func threeDisablesIn30SecondsRecreateWithBackoff() {
        var machine = running()
        _ = machine.handle(.tapDisabled, now: 10)
        _ = machine.handle(.tapDisabled, now: 20)
        let r5 = machine.handle(.tapDisabled, now: 30)
        #expect(r5 == [.destroyTap, .notifyReset, .scheduleRetry(after: 0.5)])
        #expect(machine.publicState(wallClockOffset: 0) == .recovering(nextAttempt: Date(timeIntervalSince1970: 30.5)))
        let r6 = machine.handle(.retryTimerFired, now: 30.5)
        #expect(r6 == [.createTap])
        // A recreated tap resets handlers again.
        let r7 = machine.handle(.tapCreated, now: 30.6)
        #expect(r7 == [.notifyReset])

        // Trouble continues: the back-off doubles.
        _ = machine.handle(.tapDisabled, now: 31)
        _ = machine.handle(.tapDisabled, now: 32)
        let r8 = machine.handle(.tapDisabled, now: 33)
        #expect(r8 == [.destroyTap, .notifyReset, .scheduleRetry(after: 1)])
        _ = machine.handle(.retryTimerFired, now: 34)
        let r9 = machine.handle(.tapCreateFailed, now: 34)
        #expect(r9 == [.scheduleRetry(after: 2)])
    }

    @Test func disablesSpreadOverMoreThan30SecondsOnlyReenable() {
        var machine = running()
        let r10 = machine.handle(.tapDisabled, now: 0)
        #expect(r10 == [.reenableTap, .notifyReset])
        let r11 = machine.handle(.tapDisabled, now: 20)
        #expect(r11 == [.reenableTap, .notifyReset])
        let r12 = machine.handle(.tapDisabled, now: 40)
        #expect(r12 == [.reenableTap, .notifyReset])
        let r13 = machine.handle(.tapDisabled, now: 60)
        #expect(r13 == [.reenableTap, .notifyReset])
    }

    @Test func backoffCapsAt30SecondsAndNeverStopsForGood() {
        var machine = LaneMachine()
        _ = machine.handle(.configure(hasHandlers: true, permitted: true), now: 0)
        var now = 0.0
        var delays: [Double] = []
        for _ in 0..<12 {
            let actions = machine.handle(.tapCreateFailed, now: now)
            guard case .scheduleRetry(let delay) = actions.last else {
                Issue.record("expected a retry, got \(actions)")
                return
            }
            delays.append(delay)
            now += delay
            let r14 = machine.handle(.retryTimerFired, now: now)
            #expect(r14 == [.createTap])
        }
        #expect(delays.prefix(4) == [0.5, 1, 2, 4])
        #expect(delays.last == 30)
    }

    @Test func backoffStartsOverAfter60QuietSeconds() {
        var machine = LaneMachine()
        _ = machine.handle(.configure(hasHandlers: true, permitted: true), now: 0)
        let r15 = machine.handle(.tapCreateFailed, now: 0)
        #expect(r15 == [.scheduleRetry(after: 0.5)])
        _ = machine.handle(.retryTimerFired, now: 0.5)
        let r16 = machine.handle(.tapCreateFailed, now: 0.5)
        #expect(r16 == [.scheduleRetry(after: 1)])
        _ = machine.handle(.retryTimerFired, now: 1.5)
        _ = machine.handle(.tapCreated, now: 1.5)
        // A minute later the lane misbehaves again: back-off starts from 0.5 s.
        _ = machine.handle(.tapDisabled, now: 100)
        _ = machine.handle(.tapDisabled, now: 101)
        let r17 = machine.handle(.tapDisabled, now: 102)
        #expect(r17 == [.destroyTap, .notifyReset, .scheduleRetry(after: 0.5)])
    }

    @Test func permissionRevokeBlocksAndRegrantRestarts() {
        var machine = running()
        let r18 = machine.handle(.configure(hasHandlers: true, permitted: false), now: 5)
        #expect(r18 == [.destroyTap, .notifyReset])
        #expect(machine.publicState(wallClockOffset: 0) == .blocked(.accessibility))
        // Retry timers that fire while blocked do nothing.
        let r19 = machine.handle(.retryTimerFired, now: 6)
        #expect(r19 == [])
        let r20 = machine.handle(.configure(hasHandlers: true, permitted: true), now: 7)
        #expect(r20 == [.createTap])
        let r21 = machine.handle(.tapCreated, now: 7)
        #expect(r21 == [])
        #expect(machine.publicState(wallClockOffset: 0) == .running)
    }

    @Test func aLateTapCreationAfterStopIsDestroyed() {
        var machine = LaneMachine()
        _ = machine.handle(.configure(hasHandlers: true, permitted: true), now: 0)
        _ = machine.handle(.configure(hasHandlers: false, permitted: true), now: 0)
        let r22 = machine.handle(.tapCreated, now: 0)
        #expect(r22 == [.destroyTap])
        #expect(machine.publicState(wallClockOffset: 0) == .off)
    }

    private func running() -> LaneMachine {
        var machine = LaneMachine()
        _ = machine.handle(.configure(hasHandlers: true, permitted: true), now: 0)
        _ = machine.handle(.tapCreated, now: 0)
        return machine
    }
}

// MARK: - Handler budget

@Suite("Input handler budget")
struct HandlerBudgetTests {
    @Test func oneCallOver200msSuspendsForFiveMinutes() {
        var budget = HandlerBudget()
        guard case .suspend(_, let until) = budget.record(duration: 0.25, now: 100) else {
            Issue.record("expected suspension")
            return
        }
        #expect(until == 400)
        #expect(budget.isSuspended(now: 399))
        let r23 = budget.resumeIfExpired(now: 399)
        #expect(!r23)
        let r24 = budget.resumeIfExpired(now: 400)
        #expect(r24)
        #expect(!budget.isSuspended(now: 400))
    }

    @Test func threeSlowCallsWithinAMinuteSuspend() {
        var budget = HandlerBudget()
        let r25 = budget.record(duration: 0.06, now: 0)
        #expect(r25 == .ok)
        let r26 = budget.record(duration: 0.01, now: 1)
        #expect(r26 == .ok)
        let r27 = budget.record(duration: 0.06, now: 30)
        #expect(r27 == .ok)
        if case .ok = budget.record(duration: 0.06, now: 59) {
            Issue.record("expected suspension on the third slow call")
        }
    }

    @Test func slowCallsSpreadOverMoreThanAMinuteAreFine() {
        var budget = HandlerBudget()
        let r28 = budget.record(duration: 0.06, now: 0)
        #expect(r28 == .ok)
        let r29 = budget.record(duration: 0.06, now: 40)
        #expect(r29 == .ok)
        let r30 = budget.record(duration: 0.06, now: 80)
        #expect(r30 == .ok)
        let r31 = budget.record(duration: 0.06, now: 120)
        #expect(r31 == .ok)
    }
}

// MARK: - Router with fake taps

final class FakeTap: EventTap, @unchecked Sendable {
    let lane: InputLane
    let callback: @Sendable (CGEventType, CGEvent) -> CGEvent?
    private let lock = NSLock()
    private(set) var enableCount = 0
    private(set) var invalidated = false

    init(lane: InputLane, callback: @escaping @Sendable (CGEventType, CGEvent) -> CGEvent?) {
        self.lane = lane
        self.callback = callback
    }

    func enable() { lock.withLock { enableCount += 1 } }
    func invalidate() { lock.withLock { invalidated = true } }
    var isInvalidated: Bool { lock.withLock { invalidated } }
    var enables: Int { lock.withLock { enableCount } }

    func send(_ type: CGEventType, _ event: CGEvent) -> CGEvent? {
        callback(type, event)
    }
}

final class FakeTapBackend: EventTapBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var created: [FakeTap] = []
    var failNext = 0

    func makeTap(lane: InputLane, mask: CGEventMask, callback: @escaping @Sendable (CGEventType, CGEvent) -> CGEvent?) -> (any EventTap)? {
        lock.withLock {
            if failNext > 0 {
                failNext -= 1
                return nil
            }
            let tap = FakeTap(lane: lane, callback: callback)
            created.append(tap)
            return tap
        }
    }

    func taps(_ lane: InputLane) -> [FakeTap] {
        lock.withLock { created.filter { $0.lane == lane } }
    }

    func live(_ lane: InputLane) -> FakeTap? {
        taps(lane).last { !$0.isInvalidated }
    }
}

/// A manual clock: time moves only when a test or a handler advances it, and scheduled
/// retries run when the test fires them.
final class ManualClock: Sendable {
    let time = Mutex(1000.0)
    let pending = Mutex<[(Double, @Sendable () -> Void)]>([])

    var clock: InputRouterClock {
        InputRouterClock(
            now: { [self] in time.withLock { $0 } },
            schedule: { [self] after, work in
                let due = time.withLock { $0 } + after
                pending.withLock { $0.append((due, work)) }
            }
        )
    }

    func advance(_ seconds: Double) {
        time.withLock { $0 += seconds }
    }

    func fireDue() {
        let now = time.withLock { $0 }
        let due = pending.withLock { list -> [@Sendable () -> Void] in
            let ready = list.filter { $0.0 <= now }.map(\.1)
            list.removeAll { $0.0 <= now }
            return ready
        }
        due.forEach { $0() }
    }
}

final class Counter: Sendable {
    let value = Mutex(0)
    func bump() { value.withLock { $0 += 1 } }
    var count: Int { value.withLock { $0 } }
}

private func keyDown() -> CGEvent {
    CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!
}

@Suite("InputRouter with fake taps")
struct InputRouterTests {
    @Test func registeringCreatesTheTapAndSwallowsAsTold() throws {
        let backend = FakeTapBackend()
        let router = InputRouter(backend: backend, clock: ManualClock().clock)
        let calls = Counter()
        router.registerKey(moduleID: "a", label: "k", onReset: { _ in }) { _, _, _, _ in
            calls.bump()
            return .swallow
        }
        router.drain()
        let tap = try #require(backend.live(.keyboard))
        #expect(router.state(of: .keyboard) == .running)
        #expect(router.state(of: .pointer) == .off)
        #expect(tap.send(.keyDown, keyDown()) == nil)
        #expect(calls.count == 1)
    }

    @Test func aDisabledTapIsReenabledAndEveryHandlerReset() throws {
        let backend = FakeTapBackend()
        let router = InputRouter(backend: backend, clock: ManualClock().clock)
        let resetsA = Counter()
        let resetsB = Counter()
        router.registerKey(moduleID: "a", label: "k", onReset: { _ in resetsA.bump() }) { _, _, _, _ in .passThrough }
        router.registerKey(moduleID: "b", label: "k", onReset: { _ in resetsB.bump() }) { _, _, _, _ in .passThrough }
        router.drain()
        let tap = try #require(backend.live(.keyboard))
        _ = tap.send(.tapDisabledByTimeout, keyDown())
        router.drain()
        #expect(tap.enables == 1)
        #expect(resetsA.count == 1)
        #expect(resetsB.count == 1)
    }

    @Test func repeatedDisablesRecreateTheTap() throws {
        let backend = FakeTapBackend()
        let manual = ManualClock()
        let router = InputRouter(backend: backend, clock: manual.clock)
        let calls = Counter()
        router.registerKey(moduleID: "a", label: "k", onReset: { _ in }) { _, _, _, _ in
            calls.bump()
            return .passThrough
        }
        router.drain()
        let first = try #require(backend.live(.keyboard))
        for _ in 0..<3 {
            _ = first.send(.tapDisabledByTimeout, keyDown())
            manual.advance(1)
        }
        router.drain()
        #expect(first.isInvalidated)
        if case .recovering = router.state(of: .keyboard) {} else {
            Issue.record("expected recovering, got \(router.state(of: .keyboard))")
        }
        manual.advance(1)
        manual.fireDue()
        router.drain()
        let second = try #require(backend.live(.keyboard))
        #expect(second !== first)
        #expect(router.state(of: .keyboard) == .running)
        // A late disable from the destroyed tap is ignored.
        _ = first.send(.tapDisabledByTimeout, keyDown())
        router.drain()
        #expect(second.enables == 0)
        _ = second.send(.keyDown, keyDown())
        #expect(calls.count == 1)
    }

    @Test func aSlowHandlerIsSuspendedAloneAndEventsPass() throws {
        let backend = FakeTapBackend()
        let manual = ManualClock()
        let router = InputRouter(backend: backend, clock: manual.clock)
        let events = Mutex<[InputRouterEvent]>([])
        router.setEventHandler { event in events.withLock { $0.append(event) } }
        let slowCalls = Counter()
        let slowResets = Counter()
        let fastCalls = Counter()
        router.registerKey(moduleID: "slow", label: "k", priority: 1, onReset: { _ in slowResets.bump() }) { _, _, _, _ in
            slowCalls.bump()
            manual.advance(0.3) // looks like a 300 ms handler
            return .swallow
        }
        router.registerKey(moduleID: "fast", label: "k", priority: 2, onReset: { _ in }) { _, _, _, _ in
            fastCalls.bump()
            return .passThrough
        }
        router.drain()
        let tap = try #require(backend.live(.keyboard))

        #expect(tap.send(.keyDown, keyDown()) == nil) // the slow one still decides this event
        #expect(slowResets.count == 1)
        #expect(events.withLock { $0 }.contains { if case .handlerSuspended(moduleID: "slow", _, _, _) = $0 { true } else { false } })

        // Suspended: skipped, the event passes, the other handler runs, the lane is fine.
        #expect(tap.send(.keyDown, keyDown()) != nil)
        #expect(slowCalls.count == 1)
        #expect(fastCalls.count == 1)
        #expect(router.state(of: .keyboard) == .running)

        // Five minutes later it comes back.
        manual.advance(301)
        _ = tap.send(.keyDown, keyDown())
        #expect(slowCalls.count == 2)
        #expect(events.withLock { $0 }.contains(.handlerResumed(moduleID: "slow", label: "k")))
    }

    @Test func registrationsSurviveAPermissionRevokeAndRegrant() throws {
        let backend = FakeTapBackend()
        let router = InputRouter(backend: backend, clock: ManualClock().clock)
        let calls = Counter()
        let resets = Counter()
        router.registerPointer(moduleID: "a", label: "p", onReset: { _ in resets.bump() }) { _, _ in
            calls.bump()
            return .passThrough
        }
        router.drain()
        let first = try #require(backend.live(.pointer))
        router.setPermission(granted: false)
        router.drain()
        #expect(first.isInvalidated)
        #expect(router.state(of: .pointer) == .blocked(.accessibility))
        #expect(resets.count == 1)
        router.setPermission(granted: true)
        router.drain()
        let second = try #require(backend.live(.pointer))
        _ = second.send(.scrollWheel, keyDown())
        #expect(calls.count == 1)
        #expect(router.state(of: .pointer) == .running)
    }

    @Test func suspensionPassesEventsWithoutCallingHandlers() throws {
        let backend = FakeTapBackend()
        let router = InputRouter(backend: backend, clock: ManualClock().clock)
        let calls = Counter()
        router.registerKey(moduleID: "a", label: "k", onReset: { _ in }) { _, _, _, _ in
            calls.bump()
            return .swallow
        }
        router.drain()
        let tap = try #require(backend.live(.keyboard))
        router.setSuspended(true)
        #expect(tap.send(.keyDown, keyDown()) != nil)
        router.setSuspended(false)
        #expect(tap.send(.keyDown, keyDown()) == nil)
        #expect(calls.count == 1)
    }

    @Test func cancellingAStaleRegistrationKeepsItsReplacement() throws {
        let backend = FakeTapBackend()
        let router = InputRouter(backend: backend, clock: ManualClock().clock)
        let first = router.registerKey(moduleID: "a", label: "k", onReset: { _ in }) { _, _, _, _ in .passThrough }
        let calls = Counter()
        router.registerKey(moduleID: "a", label: "k", onReset: { _ in }) { _, _, _, _ in
            calls.bump()
            return .passThrough
        }
        first.cancel()
        router.drain()
        let tap = try #require(backend.live(.keyboard))
        _ = tap.send(.keyDown, keyDown())
        #expect(calls.count == 1)
    }

    @Test func aFailedTapCreationRetries() throws {
        let backend = FakeTapBackend()
        backend.failNext = 1
        let manual = ManualClock()
        let router = InputRouter(backend: backend, clock: manual.clock)
        router.registerMedia(moduleID: "a", label: "m", onReset: { _ in }) { _, _, _ in .passThrough }
        router.drain()
        #expect(backend.live(.media) == nil)
        manual.advance(0.5)
        manual.fireDue()
        router.drain()
        #expect(backend.live(.media) != nil)
        #expect(router.state(of: .media) == .running)
    }
}
