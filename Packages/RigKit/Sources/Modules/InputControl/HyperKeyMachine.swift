import Foundation

/// Caps Lock as a Hyper key. hidutil maps Caps Lock to F18 (through the effects journal,
/// §5); this machine turns F18 into Control-Option-Shift-Command for the keys pressed
/// while it is held. Pure, so the keyboard lane handler runs it under a lock.
///
/// A lost F18 key-up must not leave every later key with Hyper added (C6). The lane's
/// reset callback clears the state when the tap was disabled, recreated or suspended
/// (§4); in addition, once F18 has not been seen down for `recheckAfter`, the next key
/// asks the HID state whether F18 is still down and drops Hyper if it is not.
struct HyperKeyMachine: Sendable, Equatable {
    enum EventKind: Sendable {
        case keyDown
        case keyUp
        /// flagsChanged and anything else on the keyboard lane.
        case other
    }

    enum Action: Equatable, Sendable {
        case passThrough
        case swallow
        /// Caps Lock was tapped alone: swallow it and send Escape.
        case swallowAndSendEscape
        /// Add the four Hyper modifiers to this event.
        case addHyperFlags
    }

    /// Caps Lock released within this many seconds, with no other key, is a tap.
    static let tapWindow: Double = 0.30
    static let recheckAfter: Double = 2.0

    var enabled = false
    var tapEscape = true
    private(set) var held = false
    private(set) var usedWithOtherKey = false
    private(set) var pressedAt: Double = 0
    private(set) var confirmedAt: Double = 0

    /// `triggerIsDown` is only called when the hold needs confirming, which is rare.
    mutating func handle(isTrigger: Bool, kind: EventKind, now: Double, triggerIsDown: () -> Bool) -> Action {
        if isTrigger {
            switch kind {
            case .keyDown:
                guard enabled else { return .passThrough }
                if !held {
                    held = true
                    usedWithOtherKey = false
                    pressedAt = now
                }
                confirmedAt = now
                return .swallow
            case .keyUp:
                guard enabled else { return .passThrough }
                let isTap = held && !usedWithOtherKey && tapEscape && (now - pressedAt) < Self.tapWindow
                held = false
                usedWithOtherKey = false
                return isTap ? .swallowAndSendEscape : .swallow
            case .other:
                return .passThrough
            }
        }

        guard kind != .other, enabled, held else { return .passThrough }
        if now - confirmedAt >= Self.recheckAfter {
            guard triggerIsDown() else {
                reset()
                return .passThrough
            }
            confirmedAt = now
        }
        usedWithOtherKey = true
        return .addHyperFlags
    }

    mutating func reset() {
        held = false
        usedWithOtherKey = false
    }
}
