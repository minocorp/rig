import Carbon.HIToolbox
import CoreGraphics
import CoreKit

/// What the key handler asks the main actor to do. The handler only decides; the main actor
/// acts, in the order the commands were sent.
enum SwitcherCommand: Equatable, Sendable {
    /// Collect windows and show the switcher for a new session.
    case begin(sessionID: UInt64, reverse: Bool)
    case step(reverse: Bool)
    /// Focus the selected window of `sessionID` (the hold modifiers were released, or Return).
    case commit(sessionID: UInt64)
    /// Close the switcher of `sessionID` without focusing anything.
    case cancel(sessionID: UInt64)
    case clearSearch
    case appendSearch(String)
    case backspace
    case closeSelected
    case quitSelected
    case toggleMinimizeSelected
}

/// The switcher's key state, read and written only under a lock by the keyboard-lane
/// handler (§4: snapshot, decide, return). It never calls AX, XPC, files or TIS; the
/// search character comes from `KeyboardLayoutCache` through `searchCharacter`.
struct SwitcherKeyMachine: Sendable {
    static let defaultCycleSpec = HotkeySpec(keyCode: UInt32(kVK_Tab), modifiers: ["option"])
    static let modifierMask: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]

    var isActive = false
    var isLoaded = false
    var sessionID: UInt64 = 0
    var pendingSteps = 0
    var pendingCommitOnLoad = false
    var hasSearchQuery = false
    var cycleSpec: HotkeySpec? = Self.defaultCycleSpec

    struct Output: Equatable, Sendable {
        var decision: InputDecision
        var command: SwitcherCommand?

        static let passThrough = Output(decision: .passThrough, command: nil)
        static let swallow = Output(decision: .swallow, command: nil)
    }

    /// The modifiers that must stay down for the session to continue. Shift is excluded
    /// because it only reverses the direction.
    private static func holdModifiers(_ spec: HotkeySpec) -> CGEventFlags {
        spec.cgEventFlags.subtracting(.maskShift)
    }

    /// The modifier that turns W, M and Q into window actions; without it they are search
    /// text. ⌘, or the first modifier the shortcut itself is not held with.
    static func actionModifier(for spec: HotkeySpec?) -> String? {
        let held = spec?.modifiers ?? []
        return ["command", "option", "control", "shift"].first { !held.contains($0) }
    }

    static func actionModifierSymbol(for spec: HotkeySpec?) -> String? {
        switch actionModifier(for: spec) {
        case "command": "⌘"
        case "option": "⌥"
        case "control": "⌃"
        case "shift": "⇧"
        default: nil
        }
    }

    private func isAction(_ activeMods: CGEventFlags) -> Bool {
        guard let modifier = Self.actionModifier(for: cycleSpec) else { return false }
        return activeMods.contains(HotkeySpec(keyCode: 0, modifiers: [modifier]).cgEventFlags)
    }

    mutating func handle(
        type: CGEventType,
        keyCode: UInt32,
        flags: CGEventFlags,
        searchCharacter: (UInt32) -> String?
    ) -> Output {
        let activeMods = flags.intersection(Self.modifierMask)
        switch type {
        case .flagsChanged:
            return handleFlagsChanged(activeMods)
        case .keyUp:
            return isActive ? .swallow : .passThrough
        case .keyDown:
            return handleKeyDown(keyCode: keyCode, activeMods: activeMods, searchCharacter: searchCharacter)
        default:
            return .passThrough
        }
    }

    private mutating func handleFlagsChanged(_ activeMods: CGEventFlags) -> Output {
        guard isActive else { return .passThrough }
        guard let spec = cycleSpec else {
            // The shortcut was removed mid-session; nothing can end it by release any more.
            return endStale()
        }
        let hold = Self.holdModifiers(spec)
        guard !hold.isEmpty, !activeMods.contains(hold) else { return .passThrough }
        isActive = false
        if !isLoaded {
            pendingCommitOnLoad = true
        }
        return Output(decision: .swallow, command: .commit(sessionID: sessionID))
    }

    /// Ends a session whose release was never seen (W3): the event that revealed it passes
    /// through, and nothing is focused, because the user's intent is unknown.
    private mutating func endStale() -> Output {
        isActive = false
        pendingCommitOnLoad = false
        pendingSteps = 0
        hasSearchQuery = false
        return Output(decision: .passThrough, command: .cancel(sessionID: sessionID))
    }

    private mutating func handleKeyDown(
        keyCode: UInt32,
        activeMods: CGEventFlags,
        searchCharacter: (UInt32) -> String?
    ) -> Output {
        // W3: a lost flagsChanged (another handler swallowed it, or the lane reset without
        // us noticing) must not leave the switcher swallowing every key. If the hold
        // modifiers are no longer down at a keyDown, the user has already let go.
        if isActive {
            guard let spec = cycleSpec else { return endStale() }
            let hold = Self.holdModifiers(spec)
            if !hold.isEmpty, !activeMods.contains(hold) {
                return endStale()
            }
        }

        if let spec = cycleSpec, keyCode == spec.keyCode {
            let required = spec.cgEventFlags
            let forwardMatch = activeMods == required
            let reverseMatch = !required.contains(.maskShift) && activeMods == required.union(.maskShift)
            let reverseTabWhileActive = isActive
                && keyCode == UInt32(kVK_Tab)
                && activeMods.contains(.maskShift)
            if forwardMatch || reverseMatch || reverseTabWhileActive {
                let reverse = reverseMatch || reverseTabWhileActive
                if !isActive {
                    sessionID &+= 1
                    isActive = true
                    isLoaded = false
                    pendingSteps = reverse ? -1 : 1
                    pendingCommitOnLoad = false
                    hasSearchQuery = false
                    return Output(decision: .swallow, command: .begin(sessionID: sessionID, reverse: reverse))
                }
                if !isLoaded {
                    pendingSteps += reverse ? -1 : 1
                }
                return Output(decision: .swallow, command: .step(reverse: reverse))
            }
        }

        guard isActive else { return .passThrough }

        switch Int(keyCode) {
        case kVK_Escape:
            if hasSearchQuery {
                hasSearchQuery = false
                return Output(decision: .swallow, command: .clearSearch)
            }
            isActive = false
            pendingCommitOnLoad = false
            return Output(decision: .swallow, command: .cancel(sessionID: sessionID))

        case kVK_Return, kVK_ANSI_KeypadEnter:
            isActive = false
            if !isLoaded {
                pendingCommitOnLoad = true
            }
            return Output(decision: .swallow, command: .commit(sessionID: sessionID))

        case kVK_Tab:
            return Output(decision: .swallow, command: .step(reverse: activeMods.contains(.maskShift)))

        case kVK_DownArrow, kVK_RightArrow:
            return Output(decision: .swallow, command: .step(reverse: false))

        case kVK_UpArrow, kVK_LeftArrow:
            return Output(decision: .swallow, command: .step(reverse: true))

        case kVK_Delete:
            return Output(decision: .swallow, command: .backspace)

        case kVK_ANSI_W where isAction(activeMods):
            return Output(decision: .swallow, command: .closeSelected)

        case kVK_ANSI_Q where isAction(activeMods):
            return Output(decision: .swallow, command: .quitSelected)

        case kVK_ANSI_M where isAction(activeMods):
            return Output(decision: .swallow, command: .toggleMinimizeSelected)

        default:
            guard let character = Self.searchText(keyCode: keyCode, searchCharacter: searchCharacter) else {
                return .swallow
            }
            hasSearchQuery = true
            return Output(decision: .swallow, command: .appendSearch(character))
        }
    }

    /// Letters, digits, space and `-_./` type into the search field; other keys do nothing.
    static func searchText(keyCode: UInt32, searchCharacter: (UInt32) -> String?) -> String? {
        if keyCode == UInt32(kVK_Space) {
            return " "
        }
        guard let raw = searchCharacter(keyCode)?.lowercased(), let first = raw.first else { return nil }
        guard first.isLetter || first.isNumber || "-_./".contains(first) else { return nil }
        return String(first)
    }

    /// The keyboard lane was reset: key-ups may have been lost, so end any session and
    /// invalidate a collection still in flight. Returns the session that was active, so
    /// the main actor can close its switcher.
    mutating func laneDidReset() -> UInt64? {
        let ended = isActive ? sessionID : nil
        isActive = false
        isLoaded = false
        pendingCommitOnLoad = false
        pendingSteps = 0
        hasSearchQuery = false
        sessionID &+= 1
        return ended
    }

    /// The main actor closed the switcher of `session`. A newer session that the key
    /// handler has already begun is left alone.
    mutating func didDismiss(session: UInt64) {
        guard sessionID == session else { return }
        isActive = false
        isLoaded = false
        pendingSteps = 0
        pendingCommitOnLoad = false
        hasSearchQuery = false
    }

    /// Takes the commit that was requested before `session` finished loading.
    mutating func consumePendingCommit(session: UInt64) -> Bool {
        guard sessionID == session, pendingCommitOnLoad else { return false }
        pendingCommitOnLoad = false
        return true
    }

    /// Whether `session` is current and its windows have arrived.
    func isLoaded(session: UInt64) -> Bool {
        sessionID == session && isLoaded
    }

    /// Windows for `session` arrived. Marks the session loaded when it is still active and
    /// returns the state the main actor should act on, or nil for a stale session.
    mutating func collectionDidLoad(session: UInt64) -> SwitcherKeyMachine? {
        guard sessionID == session else { return nil }
        if isActive {
            isLoaded = true
        }
        return self
    }

    /// The session found no windows: end it.
    mutating func collectionWasEmpty(session: UInt64) {
        guard sessionID == session else { return }
        isActive = false
        pendingCommitOnLoad = false
    }
}
