import AppKit
import Foundation
import os
import Synchronization

public enum RuntimeError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The runtime closed: the module stopped, failed or was replaced.
    case closed
    /// `rt.blocking` gave up waiting. The work itself may still finish on the work queue.
    case timedOut(String)
    case typeMismatch

    public var description: String {
        switch self {
        case .closed: return "the module is no longer running"
        case .timedOut(let label): return "\(label) timed out"
        case .typeMismatch: return "coalesced work returned a different type"
        }
    }
}

public enum NotificationSource: Sendable {
    case `default`
    case workspace
    case distributed

    @MainActor
    var center: NotificationCenter {
        switch self {
        case .default: return NotificationCenter.default
        case .workspace: return NSWorkspace.shared.notificationCenter
        case .distributed: return DistributedNotificationCenter.default()
        }
    }
}

/// Cancels one resource early. The runtime cancels everything it made when it closes, so
/// keeping a handle is only needed to stop a timer, watch or task sooner.
@MainActor
public final class RuntimeHandle {
    private var action: (() -> Void)?

    init(_ action: @escaping () -> Void) {
        self.action = action
    }

    static var inert: RuntimeHandle { RuntimeHandle {} }

    public func cancel() {
        let action = self.action
        self.action = nil
        action?()
    }
}

/// Knows whether the Mac is asleep, for `rt.every(pauseWhileAsleep:)` (C8). A missed wake
/// notification heals itself: `SuspendingClock` stands still while the Mac sleeps, so once
/// it has advanced `missedWakeGrace` past the sleep notification, the Mac is awake.
@MainActor
public final class SleepMonitor {
    public static let shared = SleepMonitor(observeWorkspace: true)

    public private(set) var isAsleep = false
    private var sleptAt: SuspendingClock.Instant?
    private var observers: [NSObjectProtocol] = []
    private let missedWakeGrace: Duration

    init(observeWorkspace: Bool, missedWakeGrace: Duration = .seconds(30)) {
        self.missedWakeGrace = missedWakeGrace
        guard observeWorkspace else { return }
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            // rig-allow: assume-isolated observer registered with queue: .main
            MainActor.assumeIsolated { self?.willSleep() }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            // rig-allow: assume-isolated observer registered with queue: .main
            MainActor.assumeIsolated { self?.didWake() }
        })
    }

    func willSleep() {
        isAsleep = true
        sleptAt = SuspendingClock.now
    }

    func didWake() {
        isAsleep = false
        sleptAt = nil
    }

    /// Whether paused timers should skip this tick.
    var shouldPause: Bool {
        guard isAsleep, let sleptAt else { return false }
        if SuspendingClock.now - sleptAt > missedWakeGrace {
            RigLog.core.info("no wake notification after sleep; resuming timers")
            didWake()
            return false
        }
        return true
    }
}

// MARK: - Blocking work

/// The module's serial work queue for blocking calls (§3.2). Work cannot be cancelled once
/// queued, so with `coalesce` at most one call per label waits behind the running one;
/// later callers share its result.
final class BlockingWork: Sendable {
    private final class Job: Sendable {
        private let waiters = Mutex<[@Sendable (Result<any Sendable, any Error>) -> Void]>([])

        func add(_ waiter: @escaping @Sendable (Result<any Sendable, any Error>) -> Void) {
            waiters.withLock { $0.append(waiter) }
        }

        func finish(_ result: Result<any Sendable, any Error>) {
            let all = waiters.withLock { list -> [@Sendable (Result<any Sendable, any Error>) -> Void] in
                let copy = list
                list.removeAll()
                return copy
            }
            for waiter in all {
                waiter(result)
            }
        }
    }

    let queue: DispatchQueue
    private let queued = Mutex<[String: Job]>([:])

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    func submit<T: Sendable>(
        label: String,
        coalesce: Bool,
        timeout: Duration,
        _ body: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, any Error>) in
            let once = OnceContinuation(continuation)
            let timer = Mutex<Task<Void, Never>?>(nil)
            let waiter: @Sendable (Result<any Sendable, any Error>) -> Void = { result in
                let typed: Result<T, any Error> = result.flatMap { value in
                    if let value = value as? T { return .success(value) }
                    return .failure(RuntimeError.typeMismatch)
                }
                _ = once.resume(with: typed)
                timer.withLock { $0 }?.cancel()
            }
            let timeoutTask = Task {
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled else { return }
                _ = once.resume(throwing: RuntimeError.timedOut(label))
            }
            timer.withLock { $0 = timeoutTask }
            if once.isResumed {
                timeoutTask.cancel()
            }

            // Joining an existing job and registering a new one happen under one lock;
            // callers run concurrently, so a separate check-then-insert would let each
            // of them queue its own job.
            let job: Job
            if coalesce {
                let (found, isNew) = queued.withLock { jobs -> (Job, Bool) in
                    if let existing = jobs[label] {
                        existing.add(waiter)
                        return (existing, false)
                    }
                    let fresh = Job()
                    fresh.add(waiter)
                    jobs[label] = fresh
                    return (fresh, true)
                }
                guard isNew else { return }
                job = found
            } else {
                job = Job()
                job.add(waiter)
            }
            queue.async { [self] in
                if coalesce {
                    self.queued.withLock { jobs in
                        if jobs[label] === job { jobs[label] = nil }
                    }
                }
                #if DEBUG
                dispatchPrecondition(condition: .notOnQueue(.main))
                #endif
                let result: Result<any Sendable, any Error> = Result { try body() }
                job.finish(result)
            }
        }
    }
}

// MARK: - Registrars

/// `rt.input`: handlers on the InputRouter's lanes, removed when the runtime closes.
/// `onReset` is required: it runs whenever the lane's tap is re-enabled, recreated or
/// stopped, and must clear transient state such as held modifiers (W3, C6).
@MainActor
public final class InputRegistrar {
    public let moduleID: String
    private let router: InputRouter
    private let lanes: Set<InputLane>
    private var isClosed = false

    init(moduleID: String, router: InputRouter, lanes: Set<InputLane>) {
        self.moduleID = moduleID
        self.router = router
        self.lanes = lanes
    }

    @discardableResult
    public func key(
        _ label: String,
        priority: Int = 100,
        onReset: @escaping LaneResetHandler,
        _ handler: @escaping KeyHandler
    ) -> InputRegistration {
        guard allow(.keyboard, label) else { return dead(.keyboard, label) }
        return router.registerKey(moduleID: moduleID, label: label, priority: priority, onReset: onReset, handler: handler)
    }

    @discardableResult
    public func pointer(
        _ label: String,
        priority: Int = 100,
        onReset: @escaping LaneResetHandler,
        _ handler: @escaping PointerHandler
    ) -> InputRegistration {
        guard allow(.pointer, label) else { return dead(.pointer, label) }
        return router.registerPointer(moduleID: moduleID, label: label, priority: priority, onReset: onReset, handler: handler)
    }

    @discardableResult
    public func media(
        _ label: String,
        priority: Int = 100,
        onReset: @escaping LaneResetHandler,
        _ handler: @escaping MediaKeyHandler
    ) -> InputRegistration {
        guard allow(.media, label) else { return dead(.media, label) }
        return router.registerMedia(moduleID: moduleID, label: label, priority: priority, onReset: onReset, handler: handler)
    }

    private func allow(_ lane: InputLane, _ label: String) -> Bool {
        guard !isClosed else { return false }
        guard lanes.contains(lane) else {
            RigLog.input.fault("\(self.moduleID, privacy: .public).\(label, privacy: .public): lane \(lane.rawValue, privacy: .public) is not in the module descriptor")
            return false
        }
        return true
    }

    private func dead(_ lane: InputLane, _ label: String) -> InputRegistration {
        InputRegistration(lane: lane, moduleID: moduleID, label: label) {}
    }

    func close() {
        isClosed = true
        router.removeAll(moduleID: moduleID)
    }
}

/// `rt.hotkeys`: Carbon hotkeys and tap shortcut observers, unbound when the runtime closes.
@MainActor
public final class HotkeyRegistrar {
    public let moduleID: String
    private weak var registry: HotkeyRegistry?
    private var isClosed = false

    init(moduleID: String, registry: HotkeyRegistry?) {
        self.moduleID = moduleID
        self.registry = registry
    }

    public func bind(_ actionID: String, _ handler: @escaping @MainActor () -> Void) {
        guard !isClosed else { return }
        let moduleID = moduleID
        registry?.bindCarbonAction(id: actionID) { [weak self] in
            guard let self, !self.isClosed else { return }
            ActivityTracker.main.run(moduleID: moduleID, label: "hotkey.\(actionID)") { handler() }
        }
    }

    public func unbind(_ actionID: String) {
        registry?.unbindCarbonAction(id: actionID)
    }

    public func observeTapShortcut(_ actionID: String, _ onChange: @escaping (HotkeySpec?) -> Void) {
        guard !isClosed else { return }
        registry?.observeTapShortcut(id: actionID, onChange: onChange)
    }

    func close() {
        isClosed = true
        registry?.unbindAllForModule(moduleID)
    }
}

/// `rt.effects`: persistent system changes through the journal (§5). Everything held is
/// released when the runtime closes.
@MainActor
public final class EffectRegistrar {
    public let owner: String
    private let allowed: Set<SystemEffectKind>
    private let journal: SystemEffects
    public private(set) var held: Set<SystemEffect> = []
    private var isClosed = false

    init(owner: String, allowed: Set<SystemEffectKind>, journal: SystemEffects) {
        self.owner = owner
        self.allowed = allowed
        self.journal = journal
    }

    public func hold(_ effect: SystemEffect) async throws {
        guard !isClosed else { throw RuntimeError.closed }
        guard allowed.contains(effect.kind) else { throw SystemEffectError.notDeclared(effect.kind) }
        try await journal.hold(effect, owner: owner)
        if isClosed {
            // Closed while the change was being made.
            await journal.release(effect, owner: owner)
            throw RuntimeError.closed
        }
        held.insert(effect)
    }

    public func release(_ effect: SystemEffect) async {
        held.remove(effect)
        await journal.release(effect, owner: owner)
    }

    public func isHeld(_ effect: SystemEffect) -> Bool {
        held.contains(effect)
    }

    func close() async {
        isClosed = true
        held.removeAll()
        await journal.releaseAll(owner: owner)
    }
}

/// `rt.services`: XPC clients for workers and the helper (§6.2), invalidated on close.
@MainActor
public final class ServiceClients {
    public let helper: PrivilegedHelperManager?
    private let moduleID: String
    private var invalidators: [() -> Void] = []
    private var isClosed = false
    var onHealthChange: ((String, XPCHealth) -> Void)?

    init(moduleID: String, helper: PrivilegedHelperManager?) {
        self.moduleID = moduleID
        self.helper = helper
    }

    /// A client for an XPC service bundled with the app. Its health feeds the module's.
    public func xpcService<Proxy>(
        _ serviceName: String,
        defaultTimeout: Duration = .seconds(3),
        interface: @escaping @Sendable () -> NSXPCInterface
    ) -> XPCClient<Proxy> {
        let client = XPCClient<Proxy>(
            serviceName: serviceName,
            defaultTimeout: defaultTimeout,
            onHealthChange: { [weak self] health in
                Task { @MainActor [weak self] in self?.onHealthChange?(serviceName, health) }
            },
            interface: interface
        )
        if isClosed {
            client.invalidate()
        } else {
            invalidators.append { client.invalidate() }
        }
        return client
    }

    func close() {
        isClosed = true
        let all = invalidators
        invalidators.removeAll()
        for invalidate in all {
            invalidate()
        }
    }
}

// MARK: - Runtime

/// One start of one module (§3). It makes, tracks, wraps and releases the module's OS
/// resources. Once closed, none of its callbacks run again.
@MainActor
public final class ModuleRuntime {
    public let id: String
    public let generation: UInt64
    public let log: Logger
    public let config: ModuleConfigStore
    public let input: InputRegistrar
    public let hotkeys: HotkeyRegistrar
    public let effects: EffectRegistrar
    public let ax: AXClient
    public let services: ServiceClients
    public private(set) var health: ModuleHealth = .ok
    public private(set) var isOpen = true

    /// `ai.minocorp.rig.<moduleID>.work`: blocking calls run here, never on main.
    public let workQueue: DispatchQueue
    let watchQueue: DispatchQueue
    let toolQueue: DispatchQueue

    var onHealthChange: ((ModuleHealth) -> Void)?

    private let settingsContext: ModuleSettingsContext?
    private let sleepMonitor: SleepMonitor
    private let work: BlockingWork
    private var degradations: [(key: String, reason: String)] = []
    private var cleanups: [Int: () -> Void] = [:]
    private var nextCleanupID = 0

    init(
        descriptor: ModuleDescriptor,
        generation: UInt64,
        configStore: ConfigStore,
        settingsContext: ModuleSettingsContext?,
        router: InputRouter,
        hotkeyRegistry: HotkeyRegistry?,
        effects: SystemEffects,
        ax: AXClient,
        helper: PrivilegedHelperManager?,
        sleepMonitor: SleepMonitor
    ) {
        let id = descriptor.id
        self.id = id
        self.generation = generation
        self.log = RigLog.logger(id)
        self.config = ModuleConfigStore(moduleID: id, store: configStore)
        self.input = InputRegistrar(moduleID: id, router: router, lanes: descriptor.inputLanes)
        self.hotkeys = HotkeyRegistrar(moduleID: id, registry: hotkeyRegistry)
        self.effects = EffectRegistrar(owner: id, allowed: descriptor.effects, journal: effects)
        self.ax = ax
        self.services = ServiceClients(moduleID: id, helper: helper)
        self.settingsContext = settingsContext
        self.sleepMonitor = sleepMonitor
        self.workQueue = DispatchQueue(label: RigQueueLabel.module(id, "work"), qos: .userInitiated)
        self.watchQueue = DispatchQueue(label: RigQueueLabel.module(id, "watch"), qos: .utility)
        self.toolQueue = DispatchQueue(label: RigQueueLabel.module(id, "tool"), qos: .utility)
        self.work = BlockingWork(queue: workQueue)
        services.onHealthChange = { [weak self] name, health in
            switch health {
            case .ok: self?.recover(key: "xpc.\(name)")
            case .degraded(let reason): self?.degrade("\(name): \(reason)", key: "xpc.\(name)")
            }
        }
    }

    /// The settings context, for modules not yet ported to the runtime API.
    public var context: ModuleSettingsContext {
        guard let settingsContext else {
            // rig-allow: fatal-error only test runtimes are made without a context
            preconditionFailure("this runtime was made without a settings context")
        }
        return settingsContext
    }

    /// Reports what the module observed about a permission the system cannot be asked about
    /// (System Audio Recording), so the Permissions page and other modules see it too.
    public func observedPermission(_ permission: SystemPermission, granted: Bool) {
        guard isOpen, permission == .audioCapture else { return }
        settingsContext?.permissionCenter.markAudioCaptureGranted(granted)
    }

    // MARK: Health

    /// Marks part of the module as not working. `key` lets a later `recover(key:)` clear it.
    public func degrade(_ reason: LocalizedStringResource, key: String = "module") {
        guard isOpen else { return }
        let reason = String(localized: reason)
        if let index = degradations.firstIndex(where: { $0.key == key }) {
            guard degradations[index].reason != reason else { return }
            degradations[index].reason = reason
        } else {
            degradations.append((key, reason))
            log.error("degraded: \(reason, privacy: .public)")
        }
        updateHealth()
    }

    public func recover(key: String = "module") {
        guard let index = degradations.firstIndex(where: { $0.key == key }) else { return }
        degradations.remove(at: index)
        updateHealth()
    }

    private func updateHealth() {
        let next: ModuleHealth = degradations.first.map { .degraded($0.reason) } ?? .ok
        guard next != health else { return }
        health = next
        onHealthChange?(next)
    }

    // MARK: Resources

    @discardableResult
    private func addCleanup(_ cleanup: @escaping () -> Void) -> (Int, RuntimeHandle) {
        let key = nextCleanupID
        nextCleanupID += 1
        cleanups[key] = cleanup
        let handle = RuntimeHandle { [weak self] in
            self?.cleanups.removeValue(forKey: key)?()
        }
        return (key, handle)
    }

    /// Runs `body` every `interval` in the common run loop modes, so menus and modal
    /// panels do not stop it (C8). With `pauseWhileAsleep`, ticks are skipped while the
    /// Mac sleeps and resume by themselves even if the wake notification is missed.
    @discardableResult
    public func every(
        _ interval: Duration,
        _ label: StaticString,
        pauseWhileAsleep: Bool = true,
        _ body: @escaping @MainActor () -> Void
    ) -> RuntimeHandle {
        guard isOpen else { return .inert }
        let moduleID = id
        let name = "\(label)"
        let seconds = max(interval.timeInterval, 0.01)
        let timer = Timer(timeInterval: seconds, repeats: true) { [weak self] _ in
            // rig-allow: assume-isolated timers are added to the main run loop
            MainActor.assumeIsolated {
                guard let self, self.isOpen else { return }
                if pauseWhileAsleep, self.sleepMonitor.shouldPause { return }
                ActivityTracker.main.run(moduleID: moduleID, label: name) { body() }
            }
        }
        timer.tolerance = seconds * 0.1
        RunLoop.main.add(timer, forMode: .common)
        return addCleanup { timer.invalidate() }.1
    }

    /// Like `every`, but once.
    @discardableResult
    public func after(_ delay: Duration, _ label: StaticString, _ body: @escaping @MainActor () -> Void) -> RuntimeHandle {
        guard isOpen else { return .inert }
        let moduleID = id
        let name = "\(label)"
        let key = nextCleanupID
        let timer = Timer(timeInterval: max(delay.timeInterval, 0), repeats: false) { [weak self] _ in
            // rig-allow: assume-isolated timers are added to the main run loop
            MainActor.assumeIsolated {
                guard let self, self.isOpen else { return }
                self.cleanups.removeValue(forKey: key)
                ActivityTracker.main.run(moduleID: moduleID, label: name) { body() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        return addCleanup { timer.invalidate() }.1
    }

    @discardableResult
    public func observe(
        _ source: NotificationSource,
        _ name: Notification.Name,
        object: Any? = nil,
        _ label: StaticString,
        _ body: @escaping @MainActor (Notification) -> Void
    ) -> RuntimeHandle {
        guard isOpen else { return .inert }
        let center = source.center
        let moduleID = id
        let labelName = "\(label)"
        let token = center.addObserver(forName: name, object: object, queue: .main) { [weak self] note in
            let box = UncheckedBox(note)
            // rig-allow: assume-isolated observer registered with queue: .main
            MainActor.assumeIsolated {
                guard let self, self.isOpen else { return }
                ActivityTracker.main.run(moduleID: moduleID, label: labelName) { body(box.value) }
            }
        }
        return addCleanup { center.removeObserver(token) }.1
    }

    /// Watches a file or folder. The watch re-arms when the target is deleted, renamed,
    /// replaced or becomes readable again (A7, M9). Read the file with `blocking`.
    @discardableResult
    public func watch(
        _ url: URL,
        _ label: StaticString,
        debounce: Duration = .milliseconds(300),
        _ body: @escaping @MainActor () -> Void
    ) -> RuntimeHandle {
        guard isOpen else { return .inert }
        let moduleID = id
        let labelName = "\(label)"
        let watcher = FileWatcher(url: url, queue: watchQueue, debounce: debounce) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isOpen else { return }
                ActivityTracker.main.run(moduleID: moduleID, label: labelName) { body() }
            }
        }
        watcher.start()
        return addCleanup { watcher.cancel() }.1
    }

    /// A task on the main actor, cancelled when the runtime closes.
    @discardableResult
    public func task(_ label: StaticString, _ body: @escaping @MainActor () async -> Void) -> RuntimeHandle {
        guard isOpen else { return .inert }
        let key = nextCleanupID
        let task = Task { @MainActor [weak self] in
            guard let self, self.isOpen else { return }
            await body()
            self.cleanups.removeValue(forKey: key)
        }
        return addCleanup { task.cancel() }.1
    }

    /// Runs `body` on the module's work queue. Past `timeout` the caller gets
    /// `RuntimeError.timedOut` and the module is degraded until a call with this label
    /// succeeds again. With `coalesce`, at most one call per label waits in the queue.
    public func blocking<T: Sendable>(
        _ label: StaticString,
        timeout: Duration = .seconds(2),
        coalesce: Bool = false,
        _ body: @escaping @Sendable () throws -> T
    ) async throws -> T {
        guard isOpen else { throw RuntimeError.closed }
        let name = "\(label)"
        do {
            let value = try await work.submit(label: name, coalesce: coalesce, timeout: timeout, body)
            recover(key: "blocking.\(name)")
            return value
        } catch RuntimeError.timedOut(let what) {
            degrade("Took too long: \(what)", key: "blocking.\(what)")
            throw RuntimeError.timedOut(what)
        }
    }

    /// Runs a command-line tool off the main thread; terminated past `timeout`.
    public func run(_ tool: URL, _ args: [String], timeout: Duration) async throws -> ToolResult {
        guard isOpen else { throw RuntimeError.closed }
        return try await ToolRunner.run(tool, args, timeout: timeout, on: toolQueue)
    }

    /// Registers cleanup for a resource made outside the runtime (modules not yet ported).
    @discardableResult
    public func onClose(_ cleanup: @escaping @MainActor () -> Void) -> RuntimeHandle {
        guard isOpen else {
            cleanup()
            return .inert
        }
        return addCleanup(cleanup).1
    }

    // MARK: Closing

    /// Releases everything except effects, synchronously. Used directly when quitting ran
    /// out of time; effects are then released all at once.
    func closeResources() {
        guard isOpen else { return }
        isOpen = false
        let pending = cleanups.sorted { $0.key > $1.key }.map(\.value)
        cleanups.removeAll()
        for cleanup in pending {
            cleanup()
        }
        input.close()
        hotkeys.close()
        services.close()
        ax.cancelAllObservations()
        onHealthChange = nil
    }

    func close() async {
        let wasOpen = isOpen
        closeResources()
        if wasOpen {
            await effects.close()
        }
    }
}

extension Duration {
    var timeInterval: TimeInterval {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
