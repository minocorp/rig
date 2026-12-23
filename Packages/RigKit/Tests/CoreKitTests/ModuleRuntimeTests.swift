import Foundation
import SwiftUI
import Synchronization
import Testing
@testable import CoreKit

@MainActor
enum RuntimeFixture {
    static func journal() -> (SystemEffects, FakeEffectsBackend) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("rig-rt-\(UUID().uuidString)")
            .appendingPathComponent("effects.json")
        let backend = FakeEffectsBackend(journalURL: url)
        return (SystemEffects(journalURL: url, backend: backend, build: "test"), backend)
    }

    static func make(
        id: String = "probe",
        lanes: Set<InputLane> = [.keyboard],
        effects: Set<SystemEffectKind> = [],
        journal: SystemEffects? = nil,
        router: InputRouter? = nil,
        sleep: SleepMonitor = SleepMonitor(observeWorkspace: false)
    ) -> ModuleRuntime {
        ModuleRuntime(
            descriptor: ModuleDescriptor(id: id, name: "Probe", symbolName: "circle", inputLanes: lanes, effects: effects),
            generation: 1,
            configStore: ConfigStore(configFileURL: ConfigStoreTests.tempURL()),
            settingsContext: nil,
            router: router ?? InputRouter(backend: FakeTapBackend()),
            hotkeyRegistry: nil,
            effects: journal ?? Self.journal().0,
            ax: AXClient(moduleID: id),
            helper: nil,
            sleepMonitor: sleep
        )
    }
}

/// Polls `condition` on the main actor; Swift Testing has no run-loop waiter.
@MainActor
func eventually(timeout: Duration = .seconds(3), _ condition: () -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let end = clock.now + timeout
    while clock.now < end {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

enum ProbeError: Error {
    case boom
}

@Suite("ModuleRuntime")
@MainActor
struct ModuleRuntimeTests {
    @Test func closingStopsTimersObserversAndTasks() async throws {
        let rt = RuntimeFixture.make()
        let ticks = Counter()
        let notes = Counter()
        let finished = Counter()
        let name = Notification.Name("rig.test.\(UUID().uuidString)")
        rt.every(.milliseconds(10), "tick") { ticks.bump() }
        rt.observe(.default, name, "note") { _ in notes.bump() }
        rt.task("loop") {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
            }
            finished.bump()
        }
        #expect(await eventually { ticks.count >= 2 })
        NotificationCenter.default.post(name: name, object: nil)
        #expect(notes.count == 1)

        await rt.close()
        let ticksAtClose = ticks.count
        NotificationCenter.default.post(name: name, object: nil)
        #expect(await eventually { finished.count == 1 })
        try await Task.sleep(for: .milliseconds(80))
        #expect(ticks.count == ticksAtClose)
        #expect(notes.count == 1)
        #expect(!rt.isOpen)

        // Whatever a late callback asks for after close is inert.
        rt.every(.milliseconds(5), "late") { ticks.bump() }
        rt.after(.milliseconds(5), "late-once") { ticks.bump() }
        try await Task.sleep(for: .milliseconds(60))
        #expect(ticks.count == ticksAtClose)
        await #expect(throws: RuntimeError.closed) {
            try await rt.blocking("late") { 1 }
        }
    }

    @Test func aHandleCancelsOneResourceEarly() async throws {
        let rt = RuntimeFixture.make()
        let ticks = Counter()
        let handle = rt.every(.milliseconds(10), "tick") { ticks.bump() }
        #expect(await eventually { ticks.count >= 1 })
        handle.cancel()
        let atCancel = ticks.count
        try await Task.sleep(for: .milliseconds(60))
        #expect(ticks.count == atCancel)
        await rt.close()
    }

    @Test func onCloseRunsCleanupOnce() async {
        let rt = RuntimeFixture.make()
        let cleaned = Counter()
        rt.onClose { cleaned.bump() }
        await rt.close()
        await rt.close()
        #expect(cleaned.count == 1)
        rt.onClose { cleaned.bump() }
        #expect(cleaned.count == 2)
    }

    @Test func blockingTimesOutDegradesAndRecovers() async throws {
        let rt = RuntimeFixture.make()
        let gate = DispatchSemaphore(value: 0)
        await #expect(throws: RuntimeError.timedOut("slow")) {
            try await rt.blocking("slow", timeout: .milliseconds(50)) { () -> Int in
                gate.wait()
                return 1
            }
        }
        #expect(rt.health == .degraded("Took too long: slow"))
        gate.signal()
        let value = try await rt.blocking("slow", timeout: .seconds(2)) { 2 }
        #expect(value == 2)
        #expect(rt.health == .ok)
        await rt.close()
    }

    @Test func blockingNeverRunsOnMain() async throws {
        let rt = RuntimeFixture.make()
        let onMain = try await rt.blocking("where") { Thread.isMainThread }
        #expect(!onMain)
        await rt.close()
    }

    @Test func coalescedCallsShareOneQueuedRun() async throws {
        let rt = RuntimeFixture.make()
        let gate = DispatchSemaphore(value: 0)
        let runs = Counter()
        let first = Task { @MainActor in
            try await rt.blocking("read", timeout: .seconds(5), coalesce: true) { () -> Int in
                gate.wait()
                runs.bump()
                return 1
            }
        }
        #expect(await eventually { true })
        try await Task.sleep(for: .milliseconds(50))
        var waiting: [Task<Int, any Error>] = []
        for _ in 0..<3 {
            waiting.append(Task { @MainActor in
                try await rt.blocking("read", timeout: .seconds(5), coalesce: true) { () -> Int in
                    runs.bump()
                    return 100 + runs.count
                }
            })
        }
        try await Task.sleep(for: .milliseconds(50))
        gate.signal()
        let firstValue = try await first.value
        var values: [Int] = []
        for task in waiting {
            values.append(try await task.value)
        }
        #expect(firstValue == 1)
        #expect(runs.count == 2)
        #expect(Set(values).count == 1)
        await rt.close()
    }

    @Test func closingReleasesHeldEffects() async throws {
        let (journal, backend) = RuntimeFixture.journal()
        let rt = RuntimeFixture.make(effects: [.hidKeyMapping], journal: journal)
        try await rt.effects.hold(.hidKeyMapping(.capsLockToF18))
        #expect(backend.world.withLock { $0.hid } == [.capsLockToF18])
        await #expect(throws: SystemEffectError.notDeclared(.pointerLinear)) {
            try await rt.effects.hold(.pointerLinear)
        }
        await rt.close()
        #expect(backend.world.withLock { $0.hid }.isEmpty)
        #expect(journal.entries.isEmpty)
        await #expect(throws: RuntimeError.closed) {
            try await rt.effects.hold(.hidKeyMapping(.capsLockToF18))
        }
    }

    @Test func closingRemovesInputHandlersAndUndeclaredLanesAreRefused() async {
        let backend = FakeTapBackend()
        let router = InputRouter(backend: backend, clock: ManualClock().clock)
        let rt = RuntimeFixture.make(lanes: [.keyboard], router: router)
        rt.input.key("k", onReset: { _ in }) { _, _, _, _ in .passThrough }
        rt.input.pointer("p", onReset: { _ in }) { _, _ in .passThrough }
        router.drain()
        #expect(router.state(of: .keyboard) == .running)
        #expect(router.state(of: .pointer) == .off)
        await rt.close()
        router.drain()
        #expect(router.state(of: .keyboard) == .off)
        rt.input.key("late", onReset: { _ in }) { _, _, _, _ in .passThrough }
        router.drain()
        #expect(router.state(of: .keyboard) == .off)
    }

    @Test func pausedTimersSkipTicksWhileAsleep() async throws {
        let sleep = SleepMonitor(observeWorkspace: false)
        let rt = RuntimeFixture.make(sleep: sleep)
        let paused = Counter()
        let always = Counter()
        rt.every(.milliseconds(10), "paused") { paused.bump() }
        rt.every(.milliseconds(10), "always", pauseWhileAsleep: false) { always.bump() }
        #expect(await eventually { paused.count >= 1 })
        sleep.willSleep()
        let pausedAtSleep = paused.count
        let alwaysAtSleep = always.count
        try await Task.sleep(for: .milliseconds(80))
        #expect(paused.count == pausedAtSleep)
        #expect(always.count > alwaysAtSleep)
        sleep.didWake()
        #expect(await eventually { paused.count > pausedAtSleep })
        await rt.close()
    }

    @Test func aMissedWakeNotificationHealsItself() async throws {
        let sleep = SleepMonitor(observeWorkspace: false, missedWakeGrace: .milliseconds(50))
        sleep.willSleep()
        #expect(sleep.shouldPause)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!sleep.shouldPause)
        #expect(!sleep.isAsleep)
    }
}

// MARK: - Host

@MainActor
final class Probe {
    var onStart: (ModuleRuntime) async throws -> Void = { _ in }
    var onStop: (ModuleRuntime) async -> Void = { _ in }
    var starts = 0
    var stops = 0
    var runtimes: [ModuleRuntime] = []

    func start(_ rt: ModuleRuntime) async throws {
        starts += 1
        runtimes.append(rt)
        try await onStart(rt)
    }

    func stop(_ rt: ModuleRuntime) async {
        stops += 1
        await onStop(rt)
    }
}

@MainActor
final class ProbeA: UtilityModule {
    static let descriptor = ModuleDescriptor(id: "probeA", name: "Probe A", symbolName: "a.circle")
    let probe = Probe()
    func start(_ rt: ModuleRuntime) async throws { try await probe.start(rt) }
    func willStop(_ rt: ModuleRuntime) async { await probe.stop(rt) }
    func makeSettingsView(_ ctx: ModuleSettingsContext) -> AnyView { AnyView(EmptyView()) }
}

@MainActor
final class ProbeB: UtilityModule {
    static let descriptor = ModuleDescriptor(id: "probeB", name: "Probe B", symbolName: "b.circle")
    let probe = Probe()
    func start(_ rt: ModuleRuntime) async throws { try await probe.start(rt) }
    func willStop(_ rt: ModuleRuntime) async { await probe.stop(rt) }
    func makeSettingsView(_ ctx: ModuleSettingsContext) -> AnyView { AnyView(EmptyView()) }
}

@Suite("ModuleHost")
@MainActor
struct ModuleHostTests {
    func makeHost(_ modules: [any UtilityModule], timing: ModuleHost.Timing) async -> ModuleHost {
        let store = ConfigStore(configFileURL: ConfigStoreTests.tempURL(), debounce: .milliseconds(1))
        await store.load()
        return ModuleHost(
            modules: modules,
            configStore: store,
            recovery: NoRecoveryStateProvider(),
            systemEffects: RuntimeFixture.journal().0,
            inputRouter: InputRouter(backend: FakeTapBackend()),
            timing: timing,
            sleepMonitor: SleepMonitor(observeWorkspace: false)
        )
    }

    func fast(start: Duration = .seconds(2), stop: Duration = .seconds(2), quit: Duration = .seconds(2), retries: [TimeInterval] = []) -> ModuleHost.Timing {
        var timing = ModuleHost.Timing()
        timing.start = start
        timing.stop = stop
        timing.quit = quit
        timing.retryDelays = retries
        return timing
    }

    @Test func aThrowingStartReleasesWhatItMadeAndRetries() async throws {
        let a = ProbeA()
        let ticks = Counter()
        a.probe.onStart = { [probe = a.probe] rt in
            rt.every(.milliseconds(5), "tick") { ticks.bump() }
            if probe.starts == 1 { throw ProbeError.boom }
        }
        let host = await makeHost([a], timing: fast(retries: [0.2]))
        await host.setModuleEnabled("probeA", enabled: true)

        if case .failed(reason: .threw(_), nextRetry: .some) = host.state(for: "probeA") {} else {
            Issue.record("expected a failure with a retry, got \(host.state(for: "probeA"))")
        }
        let first = try #require(a.probe.runtimes.first)
        #expect(!first.isOpen)
        #expect(a.probe.stops == 1)
        let afterFailure = ticks.count
        try await Task.sleep(for: .milliseconds(60))
        #expect(ticks.count == afterFailure)

        #expect(await eventually { host.state(for: "probeA").isRunning })
        #expect(a.probe.starts == 2)
        #expect(host.runtime(for: "probeA") === a.probe.runtimes.last)
        await host.shutdown()
    }

    @Test func retriesEndAndTheUserCanTryAgain() async throws {
        let a = ProbeA()
        a.probe.onStart = { _ in throw ProbeError.boom }
        let host = await makeHost([a], timing: fast(retries: [0.05]))
        await host.setModuleEnabled("probeA", enabled: true)
        #expect(await eventually { a.probe.starts == 2 })
        #expect(await eventually {
            if case .failed(reason: .threw(_), nextRetry: nil) = host.state(for: "probeA") { return true }
            return false
        })
        try await Task.sleep(for: .milliseconds(100))
        #expect(a.probe.starts == 2)

        a.probe.onStart = { _ in }
        await host.retry(moduleID: "probeA")
        #expect(host.state(for: "probeA") == .running(.ok))
        await host.shutdown()
    }

    @Test func aHungStartTimesOutWithoutHoldingUpOthers() async throws {
        let a = ProbeA()
        let b = ProbeB()
        a.probe.onStart = { _ in try await Task.sleep(for: .seconds(30)) }
        let host = await makeHost([a, b], timing: fast(start: .milliseconds(300)))
        host.configStore.setModuleEnabled("probeA", enabled: true)
        host.configStore.setModuleEnabled("probeB", enabled: true)
        let began = ContinuousClock.now
        var bRunningAfter: Duration?
        let watcher = Task { @MainActor in
            while !Task.isCancelled {
                if host.state(for: "probeB").isRunning {
                    bRunningAfter = ContinuousClock.now - began
                    return
                }
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        await host.reconcileAll()
        watcher.cancel()
        #expect(host.state(for: "probeA") == .failed(reason: .startTimeout, nextRetry: nil))
        #expect(a.probe.runtimes.first?.isOpen == false)
        let elapsed = try #require(bRunningAfter)
        #expect(elapsed < .milliseconds(250))
        await host.shutdown()
    }

    @Test func disablingStopsTheModuleAndClosesItsRuntime() async throws {
        let a = ProbeA()
        let host = await makeHost([a], timing: fast())
        await host.setModuleEnabled("probeA", enabled: true)
        #expect(host.state(for: "probeA") == .running(.ok))
        let runtime = try #require(host.runtime(for: "probeA"))
        await host.setModuleEnabled("probeA", enabled: false)
        #expect(host.state(for: "probeA") == .off)
        #expect(a.probe.stops == 1)
        #expect(!runtime.isOpen)
        #expect(host.runtime(for: "probeA") == nil)
    }

    @Test func healthChangesShowInTheState() async throws {
        let a = ProbeA()
        let host = await makeHost([a], timing: fast())
        await host.setModuleEnabled("probeA", enabled: true)
        let runtime = try #require(host.runtime(for: "probeA"))
        runtime.degrade("sensor unreadable")
        #expect(host.state(for: "probeA") == .running(.degraded("sensor unreadable")))
        runtime.recover()
        #expect(host.state(for: "probeA") == .running(.ok))
        await host.shutdown()
    }

    @Test func quittingIsCappedEvenWhenAStopHangs() async throws {
        let a = ProbeA()
        a.probe.onStop = { _ in try? await Task.sleep(for: .seconds(30)) }
        let host = await makeHost([a], timing: fast(quit: .milliseconds(300)))
        await host.setModuleEnabled("probeA", enabled: true)
        let runtime = try #require(host.runtime(for: "probeA"))
        let began = ContinuousClock.now
        await host.shutdown()
        #expect(ContinuousClock.now - began < .seconds(2))
        #expect(!runtime.isOpen)
    }

    @Test func inputSuspensionEndsByItself() async throws {
        let host = await makeHost([], timing: fast())
        let first = host.suspendInput(reason: "test", timeout: .milliseconds(100))
        let second = host.suspendInput(reason: "test", timeout: .seconds(30))
        #expect(host.isInputSuspended)
        #expect(host.inputRouter.isSuspended)
        second.end()
        #expect(host.isInputSuspended)
        #expect(await eventually { !host.isInputSuspended })
        #expect(!host.inputRouter.isSuspended)
        #expect(!first.isActive)
        first.end()
        #expect(!host.isInputSuspended)
    }
}
