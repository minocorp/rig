import Foundation

/// The event lanes of the input router (§4). Each lane has its own tap and thread.
public enum InputLane: String, Sendable, CaseIterable, Codable, Hashable {
    /// keyDown, keyUp, flagsChanged
    case keyboard
    /// other-mouse buttons, drags and scrolling
    case pointer
    /// NX_SYSDEFINED media keys
    case media
}

/// A lane's health. There is deliberately no permanent "stopped" state (K1).
public enum LaneState: Sendable, Equatable {
    /// No handlers registered.
    case off
    /// Handlers are registered but the permission is missing. Registrations are kept and
    /// the lane restarts when the permission comes back (K2).
    case blocked(SystemPermission)
    case starting
    case running
    /// The tap failed or kept being disabled; it is recreated at `nextAttempt`.
    case recovering(nextAttempt: Date)
}

/// The pure state machine of one lane. Time is seconds on a monotonic clock, passed in so
/// tests can drive sequences without real taps.
struct LaneMachine: Sendable {
    enum Event: Sendable, Equatable {
        case configure(hasHandlers: Bool, permitted: Bool)
        case tapCreated
        case tapCreateFailed
        /// `tapDisabledByTimeout` or `tapDisabledByUserInput`.
        case tapDisabled
        case retryTimerFired
    }

    enum Action: Sendable, Equatable {
        case createTap
        case destroyTap
        case reenableTap
        /// Tell every handler of the lane to drop transient state (`laneDidReset`).
        case notifyReset
        case scheduleRetry(after: Double)
    }

    /// Disables within this window count toward a recreate.
    static let disableWindow = 30.0
    /// This many disables within the window destroy and recreate the tap.
    static let disableLimit = 3
    /// After this long without trouble the back-off starts over.
    static let stableAfter = 60.0
    static let backoffBase = 0.5
    static let backoffMax = 30.0

    static func backoff(step: Int) -> Double {
        let exponent = Double(min(max(step, 0), 16))
        return min(backoffBase * pow(2, exponent), backoffMax)
    }

    enum Phase: Sendable, Equatable {
        case off
        case blocked
        case starting
        case running
        case recovering(at: Double)
    }

    private(set) var phase: Phase = .off
    private(set) var hasHandlers = false
    private(set) var permitted = true
    private(set) var disableTimes: [Double] = []
    private(set) var backoffStep = 0
    private(set) var lastTrouble: Double?
    private var hasTap = false
    private var recreating = false

    mutating func handle(_ event: Event, now: Double) -> [Action] {
        switch event {
        case .configure(let handlers, let isPermitted):
            hasHandlers = handlers
            permitted = isPermitted
            return reconcile(now: now)

        case .tapCreated:
            guard phase == .starting else {
                // A creation finished after the lane was turned off or blocked.
                return [.destroyTap]
            }
            hasTap = true
            phase = .running
            disableTimes = []
            let wasRecreate = recreating
            recreating = false
            return wasRecreate ? [.notifyReset] : []

        case .tapCreateFailed:
            guard phase == .starting else { return [] }
            hasTap = false
            return scheduleRecovery(now: now)

        case .tapDisabled:
            guard phase == .running else { return [] }
            if let lastTrouble, now - lastTrouble >= Self.stableAfter {
                backoffStep = 0
            }
            lastTrouble = now
            disableTimes = disableTimes.filter { now - $0 < Self.disableWindow } + [now]
            if disableTimes.count >= Self.disableLimit {
                disableTimes = []
                hasTap = false
                recreating = true
                return [.destroyTap, .notifyReset] + scheduleRecovery(now: now)
            }
            return [.reenableTap, .notifyReset]

        case .retryTimerFired:
            guard case .recovering(let at) = phase, now >= at - 0.001 else { return [] }
            guard hasHandlers, permitted else { return reconcile(now: now) }
            phase = .starting
            recreating = true
            return [.createTap]
        }
    }

    private mutating func scheduleRecovery(now: Double) -> [Action] {
        if let lastTrouble, now - lastTrouble >= Self.stableAfter {
            backoffStep = 0
        }
        lastTrouble = now
        let delay = Self.backoff(step: backoffStep)
        backoffStep += 1
        phase = .recovering(at: now + delay)
        return [.scheduleRetry(after: delay)]
    }

    private mutating func reconcile(now: Double) -> [Action] {
        if !hasHandlers {
            return stop(to: .off)
        }
        if !permitted {
            return stop(to: .blocked)
        }
        switch phase {
        case .off, .blocked:
            phase = .starting
            return [.createTap]
        case .starting, .running, .recovering:
            return []
        }
    }

    private mutating func stop(to next: Phase) -> [Action] {
        var actions: [Action] = []
        let wasActive: Bool
        switch phase {
        case .running, .starting, .recovering: wasActive = true
        case .off, .blocked: wasActive = false
        }
        if hasTap || phase == .starting {
            actions.append(.destroyTap)
        }
        if wasActive {
            actions.append(.notifyReset)
        }
        hasTap = false
        recreating = false
        disableTimes = []
        phase = next
        return actions
    }

    func publicState(wallClockOffset: Double) -> LaneState {
        switch phase {
        case .off: return .off
        case .blocked: return .blocked(.accessibility)
        case .starting: return .starting
        case .running: return .running
        case .recovering(let at): return .recovering(nextAttempt: Date(timeIntervalSince1970: at + wallClockOffset))
        }
    }
}

/// Per-handler time budget (§4). A handler that takes over 50 ms three times within 60 s,
/// or over 200 ms once, is suspended for five minutes: its events pass through untouched
/// and the lane and every other handler keep working.
struct HandlerBudget: Sendable, Equatable {
    static let slowThreshold = 0.050
    static let hardThreshold = 0.200
    static let slowLimit = 3
    static let window = 60.0
    static let suspension = 300.0

    enum Verdict: Sendable, Equatable {
        case ok
        case suspend(reason: String, until: Double)
    }

    private(set) var slowTimes: [Double] = []
    private(set) var suspendedUntil: Double?

    func isSuspended(now: Double) -> Bool {
        guard let suspendedUntil else { return false }
        return now < suspendedUntil
    }

    /// Clears an expired suspension. Returns true if one was cleared.
    mutating func resumeIfExpired(now: Double) -> Bool {
        guard let until = suspendedUntil, now >= until else { return false }
        suspendedUntil = nil
        slowTimes = []
        return true
    }

    mutating func record(duration: Double, now: Double) -> Verdict {
        guard !isSuspended(now: now) else { return .ok }
        if duration > Self.hardThreshold {
            return suspend(reason: "took \(Int(clamping: duration * 1000)) ms", now: now)
        }
        guard duration > Self.slowThreshold else { return .ok }
        slowTimes = slowTimes.filter { now - $0 < Self.window } + [now]
        if slowTimes.count >= Self.slowLimit {
            return suspend(reason: "took over \(Int(Self.slowThreshold * 1000)) ms \(slowTimes.count) times in \(Int(Self.window)) s", now: now)
        }
        return .ok
    }

    private mutating func suspend(reason: String, now: Double) -> Verdict {
        let until = now + Self.suspension
        suspendedUntil = until
        slowTimes = []
        return .suspend(reason: reason, until: until)
    }
}
