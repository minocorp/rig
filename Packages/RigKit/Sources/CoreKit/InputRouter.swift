import CoreGraphics
import Foundation
import PlatformCBridge
import Synchronization

public enum InputDecision: Sendable {
    case passThrough
    case swallow
}

public typealias KeyHandler = @Sendable (CGEventType, UInt32, CGEventFlags, CGEvent) -> InputDecision
public typealias PointerHandler = @Sendable (CGEventType, CGEvent) -> InputDecision
public typealias MediaKeyHandler = @Sendable (_ keyCode: Int32, _ isKeyDown: Bool, _ isRepeat: Bool) -> InputDecision
/// Called when the lane was re-enabled, recreated or stopped, or when this handler was
/// suspended or resumed: events were lost, so drop transient state (a held modifier,
/// an active switcher session, swallowed buttons) (W3, C6).
public typealias LaneResetHandler = @Sendable (InputLane) -> Void

public enum InputRouterEvent: Sendable, Equatable {
    case laneStateChanged(InputLane, LaneState)
    case handlerSuspended(moduleID: String, label: String, reason: String, until: Date)
    case handlerResumed(moduleID: String, label: String)
}

/// A handler registration. Cancelling removes the handler; a later registration with the
/// same module and label replaces it, and cancelling the old one then does nothing.
public final class InputRegistration: Sendable {
    public let lane: InputLane
    public let moduleID: String
    public let label: String
    private let onCancel: Mutex<(@Sendable () -> Void)?>

    init(lane: InputLane, moduleID: String, label: String, onCancel: @escaping @Sendable () -> Void) {
        self.lane = lane
        self.moduleID = moduleID
        self.label = label
        self.onCancel = Mutex(onCancel)
    }

    public func cancel() {
        let action = onCancel.withLock { value -> (@Sendable () -> Void)? in
            let current = value
            value = nil
            return current
        }
        action?()
    }
}

/// Time source for the router. Production uses uptime and a dispatch timer; tests drive both.
public struct InputRouterClock: Sendable {
    public var now: @Sendable () -> Double
    public var schedule: @Sendable (_ after: Double, _ work: @escaping @Sendable () -> Void) -> Void

    public init(
        now: @escaping @Sendable () -> Double,
        schedule: @escaping @Sendable (_ after: Double, _ work: @escaping @Sendable () -> Void) -> Void
    ) {
        self.now = now
        self.schedule = schedule
    }

    public static let live = InputRouterClock(
        now: { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 },
        schedule: { after, work in
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + after, execute: work)
        }
    )
}

/// Event taps without a permanent stop (§4, replaces EventTapEngine).
///
/// - Three lanes, each with its own tap and thread: keyboard, pointer, media.
/// - A disabled tap is re-enabled at once; three disables in 30 s destroy and recreate it
///   with back-off 0.5 s, 1 s, 2 s … 30 s, reset after 60 s without trouble.
/// - Every reset reaches every handler of the lane through `laneDidReset`.
/// - Each handler has a time budget; an offender is suspended alone for five minutes.
/// - Without Accessibility a lane is `blocked` and keeps its registrations; it restarts
///   when the permission returns, with no module restart (K2).
public final class InputRouter: Sendable {
    private let lanes: [InputLane: Lane]
    private let suspended = SuspensionFlag()
    private let observer = Mutex<(@Sendable (InputRouterEvent) -> Void)?>(nil)
    private let nextToken = Atomic<UInt64>(0)
    let clock: InputRouterClock

    public init(backend: any EventTapBackend = CGEventTapBackend(), clock: InputRouterClock = .live) {
        self.clock = clock
        let emitter = Emitter()
        var lanes: [InputLane: Lane] = [:]
        for lane in InputLane.allCases {
            lanes[lane] = Lane(lane: lane, backend: backend, clock: clock, emitter: emitter, suspended: suspended)
        }
        self.lanes = lanes
        emitter.router.withLock { $0 = WeakRouter(self) }
    }

    public static func eventMask(for lane: InputLane) -> CGEventMask {
        func bit(_ type: CGEventType) -> CGEventMask { 1 << CGEventMask(type.rawValue) }
        switch lane {
        case .keyboard:
            return bit(.keyDown) | bit(.keyUp) | bit(.flagsChanged)
        case .pointer:
            return bit(.scrollWheel) | bit(.otherMouseDown) | bit(.otherMouseUp) | bit(.otherMouseDragged)
        case .media:
            return 1 << 14 // NX_SYSDEFINED
        }
    }

    /// Receives lane state changes and handler suspensions, on an arbitrary thread.
    public func setEventHandler(_ handler: (@Sendable (InputRouterEvent) -> Void)?) {
        observer.withLock { $0 = handler }
    }

    func emit(_ event: InputRouterEvent) {
        let handler = observer.withLock { $0 }
        handler?(event)
    }

    /// Whether event taps may run (Accessibility).
    public func setPermission(granted: Bool) {
        for lane in lanes.values {
            lane.setPermitted(granted)
        }
    }

    /// While suspended every event passes untouched; lanes and registrations stay as they
    /// are. ModuleHost owns this through suspension tokens (§3.3).
    public func setSuspended(_ value: Bool) {
        suspended.value.store(value, ordering: .relaxed)
    }

    public var isSuspended: Bool {
        suspended.value.load(ordering: .relaxed)
    }

    public func state(of lane: InputLane) -> LaneState {
        lanes[lane]?.publicState ?? .off
    }

    public var laneStates: [InputLane: LaneState] {
        lanes.mapValues { $0.publicState }
    }

    @discardableResult
    public func registerKey(
        moduleID: String,
        label: String,
        priority: Int = 100,
        onReset: @escaping LaneResetHandler,
        handler: @escaping KeyHandler
    ) -> InputRegistration {
        register(.keyboard, moduleID: moduleID, label: label, priority: priority, onReset: onReset, function: .key(handler))
    }

    @discardableResult
    public func registerPointer(
        moduleID: String,
        label: String,
        priority: Int = 100,
        onReset: @escaping LaneResetHandler,
        handler: @escaping PointerHandler
    ) -> InputRegistration {
        register(.pointer, moduleID: moduleID, label: label, priority: priority, onReset: onReset, function: .pointer(handler))
    }

    @discardableResult
    public func registerMedia(
        moduleID: String,
        label: String,
        priority: Int = 100,
        onReset: @escaping LaneResetHandler,
        handler: @escaping MediaKeyHandler
    ) -> InputRegistration {
        register(.media, moduleID: moduleID, label: label, priority: priority, onReset: onReset, function: .media(handler))
    }

    private func register(
        _ laneID: InputLane,
        moduleID: String,
        label: String,
        priority: Int,
        onReset: @escaping LaneResetHandler,
        function: HandlerFunction
    ) -> InputRegistration {
        let token = nextToken.add(1, ordering: .relaxed).newValue
        let entry = HandlerEntry(
            moduleID: moduleID,
            label: label,
            priority: priority,
            token: token,
            function: function,
            onReset: onReset
        )
        guard let lane = lanes[laneID] else {
            return InputRegistration(lane: laneID, moduleID: moduleID, label: label) {}
        }
        lane.add(entry)
        return InputRegistration(lane: laneID, moduleID: moduleID, label: label) { [weak lane] in
            lane?.remove(token: token)
        }
    }

    /// Removes every handler of a module from every lane.
    public func removeAll(moduleID: String) {
        for lane in lanes.values {
            lane.removeAll(moduleID: moduleID)
        }
    }

    /// Removes every handler and destroys every tap, synchronously. For quitting.
    public func shutdown() {
        for lane in lanes.values {
            lane.shutdown()
        }
    }

    /// Waits until queued control work has run (tests).
    func drain() {
        for lane in lanes.values {
            lane.drain()
        }
    }
}

final class SuspensionFlag: Sendable {
    let value = Atomic<Bool>(false)
}

final class Emitter: Sendable {
    let router = Mutex<WeakRouter?>(nil)

    func emit(_ event: InputRouterEvent) {
        let target = router.withLock { $0?.value }
        target?.emit(event)
    }
}

struct WeakRouter: @unchecked Sendable {
    weak var value: InputRouter?
    init(_ value: InputRouter) { self.value = value }
}

enum HandlerFunction: Sendable {
    case key(KeyHandler)
    case pointer(PointerHandler)
    case media(MediaKeyHandler)
}

final class HandlerEntry: Sendable {
    let moduleID: String
    let label: String
    let priority: Int
    let token: UInt64
    let function: HandlerFunction
    let onReset: LaneResetHandler
    let budget = Mutex(HandlerBudget())

    var id: String { "\(moduleID).\(label)" }

    init(moduleID: String, label: String, priority: Int, token: UInt64, function: HandlerFunction, onReset: @escaping LaneResetHandler) {
        self.moduleID = moduleID
        self.label = label
        self.priority = priority
        self.token = token
        self.function = function
        self.onReset = onReset
    }
}

final class Lane: Sendable {
    private struct State {
        var machine = LaneMachine()
        var tap: (any EventTap)?
        var tapGeneration: UInt64 = 0
        var entries: [HandlerEntry] = []
        var permitted = true
        var published: LaneState = .off
    }

    let lane: InputLane
    private let backend: any EventTapBackend
    private let clock: InputRouterClock
    private let emitter: Emitter
    private let control: DispatchQueue
    private let state = Mutex(State())
    private let suspended: SuspensionFlag

    init(lane: InputLane, backend: any EventTapBackend, clock: InputRouterClock, emitter: Emitter, suspended: SuspensionFlag) {
        self.lane = lane
        self.backend = backend
        self.clock = clock
        self.emitter = emitter
        self.suspended = suspended
        self.control = DispatchQueue(label: RigQueueLabel.core("input.\(lane.rawValue).control"), qos: .userInitiated)
    }

    var publicState: LaneState {
        state.withLock { $0.published }
    }

    // MARK: Registration

    func add(_ entry: HandlerEntry) {
        state.withLock { s in
            s.entries.removeAll { $0.id == entry.id }
            s.entries.append(entry)
            s.entries.sort { $0.priority < $1.priority }
        }
        reconfigure()
    }

    func remove(token: UInt64) {
        state.withLock { s in s.entries.removeAll { $0.token == token } }
        reconfigure()
    }

    func removeAll(moduleID: String) {
        state.withLock { s in s.entries.removeAll { $0.moduleID == moduleID } }
        reconfigure()
    }

    func setPermitted(_ permitted: Bool) {
        state.withLock { $0.permitted = permitted }
        reconfigure()
    }

    func shutdown() {
        state.withLock { $0.entries.removeAll() }
        control.sync { applyNow(.configure(hasHandlers: false, permitted: state.withLock { $0.permitted })) }
    }

    func drain() {
        control.sync {}
    }

    private func reconfigure() {
        control.async { [self] in
            let (has, permitted) = state.withLock { (!$0.entries.isEmpty, $0.permitted) }
            applyNow(.configure(hasHandlers: has, permitted: permitted))
        }
    }

    // MARK: State machine

    private func applyNow(_ event: LaneMachine.Event) {
        dispatchPrecondition(condition: .onQueue(control))
        let now = clock.now()
        let actions = state.withLock { $0.machine.handle(event, now: now) }
        for action in actions {
            perform(action)
        }
        publish()
    }

    private func perform(_ action: LaneMachine.Action) {
        switch action {
        case .createTap:
            let generation = state.withLock { s -> UInt64 in
                s.tapGeneration += 1
                return s.tapGeneration
            }
            let tap = backend.makeTap(lane: lane, mask: InputRouter.eventMask(for: lane)) { [weak self] type, event in
                guard let self else { return event }
                return self.dispatch(type: type, event: event, generation: generation)
            }
            if let tap {
                state.withLock { $0.tap = tap }
                RigLog.input.info("\(self.lane.rawValue, privacy: .public) lane tap created")
                applyNow(.tapCreated)
            } else {
                RigLog.input.error("\(self.lane.rawValue, privacy: .public) lane tap could not be created")
                applyNow(.tapCreateFailed)
            }
        case .destroyTap:
            let tap = state.withLock { s -> (any EventTap)? in
                let current = s.tap
                s.tap = nil
                s.tapGeneration += 1
                return current
            }
            tap?.invalidate()
        case .reenableTap:
            RigLog.input.info("\(self.lane.rawValue, privacy: .public) lane tap disabled by macOS, re-enabling")
            state.withLock { $0.tap }?.enable()
        case .notifyReset:
            let entries = state.withLock { $0.entries }
            for entry in entries {
                entry.onReset(lane)
            }
        case .scheduleRetry(let delay):
            RigLog.input.info("\(self.lane.rawValue, privacy: .public) lane recreating in \(delay) s")
            clock.schedule(delay) { [weak self] in
                guard let self else { return }
                self.control.async { self.applyNow(.retryTimerFired) }
            }
        }
    }

    private func publish() {
        let now = clock.now()
        let offset = Date().timeIntervalSince1970 - now
        let changed = state.withLock { s -> LaneState? in
            let next = s.machine.publicState(wallClockOffset: offset)
            guard next != s.published else { return nil }
            s.published = next
            return next
        }
        if let changed {
            emitter.emit(.laneStateChanged(lane, changed))
        }
    }

    // MARK: Event dispatch (tap thread)

    private func dispatch(type: CGEventType, event: CGEvent, generation: UInt64) -> CGEvent? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            control.async { [self] in
                guard state.withLock({ $0.tapGeneration }) == generation else { return }
                applyNow(.tapDisabled)
            }
            return event
        }
        if suspended.value.load(ordering: .relaxed) {
            return event
        }
        let entries = state.withLock { $0.entries }
        guard !entries.isEmpty else { return event }

        var keyCode: UInt32 = 0
        var flags: CGEventFlags = []
        var media = RigMediaKeyInfo(keyCode: 0, isKeyDown: false, isRepeat: false)
        switch lane {
        case .keyboard:
            keyCode = UInt32(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            flags = event.flags
        case .media:
            guard type.rawValue == 14, RigParseMediaKeyEvent(event, &media) else { return event }
        case .pointer:
            break
        }

        for entry in entries {
            let now = clock.now()
            switch entry.budget.withLock({ budget -> (suspended: Bool, resumed: Bool) in
                let resumed = budget.resumeIfExpired(now: now)
                return (budget.isSuspended(now: now), resumed)
            }) {
            case (true, _):
                continue
            case (false, true):
                entry.onReset(lane)
                RigLog.input.info("handler \(entry.id, privacy: .public) resumed")
                emitter.emit(.handlerResumed(moduleID: entry.moduleID, label: entry.label))
            case (false, false):
                break
            }

            InputHandlerContext.enter()
            let start = clock.now()
            let decision: InputDecision
            switch entry.function {
            case .key(let handler):
                decision = handler(type, keyCode, flags, event)
            case .pointer(let handler):
                decision = handler(type, event)
            case .media(let handler):
                decision = handler(media.keyCode, media.isKeyDown, media.isRepeat)
            }
            let end = clock.now()
            InputHandlerContext.exit()

            let verdict = entry.budget.withLock { $0.record(duration: end - start, now: end) }
            if case .suspend(let reason, let until) = verdict {
                let offset = Date().timeIntervalSince1970 - end
                RigLog.input.error("handler \(entry.id, privacy: .public) suspended for 5 min: \(reason, privacy: .public)")
                entry.onReset(lane)
                emitter.emit(.handlerSuspended(
                    moduleID: entry.moduleID,
                    label: entry.label,
                    reason: reason,
                    until: Date(timeIntervalSince1970: until + offset)
                ))
            }
            if decision == .swallow {
                return nil
            }
        }
        return event
    }
}
