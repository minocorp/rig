import CoreGraphics
import Foundation

/// Per-window snap state: the frame to restore and the step of a repeated half shortcut.
/// Keyed by window ID, or by the pid's bit pattern when the window ID cannot be read.
/// Bounded (§9, W7): entries go when the app quits, when the window no longer exists,
/// and the oldest go past `maxEntries`.
struct SnapMemory: Sendable {
    struct RestoreEntry: Sendable, Equatable {
        let pid: pid_t
        let frame: CGRect
        let recordedAt: CFAbsoluteTime
    }

    struct CycleEntry: Sendable, Equatable {
        let pid: pid_t
        let baseAction: WindowSnapAction
        let stepIndex: Int
        let appliedFrame: CGRect
        let timestamp: CFAbsoluteTime
    }

    enum Plan: Equatable, Sendable {
        case none
        case restore(CGRect)
        case move(CGRect, effective: WindowSnapAction)
    }

    static let maxEntries = 256
    /// A repeated half shortcut within this time continues the cycle.
    static let cycleInterval: CFAbsoluteTime = 2.5
    /// ...as does one while the window is still where the last step put it.
    static let alignmentTolerance: CGFloat = 24

    private(set) var restoreFrames: [UInt32: RestoreEntry] = [:]
    private(set) var cycles: [UInt32: CycleEntry] = [:]

    static func key(windowID: UInt32?, pid: pid_t) -> UInt32 {
        windowID ?? UInt32(bitPattern: pid)
    }

    /// Decides where the window goes. Records the frame to restore the first time the
    /// window is snapped.
    mutating func plan(
        action: WindowSnapAction,
        key: UInt32,
        pid: pid_t,
        currentFrame: CGRect,
        cyclingEnabled: Bool,
        screens: [ScreenRect],
        explicitScreenIndex: Int?,
        gap: CGFloat,
        now: CFAbsoluteTime
    ) -> Plan {
        guard !screens.isEmpty else { return .none }
        if action == .restore {
            cycles.removeValue(forKey: key)
            guard let entry = restoreFrames.removeValue(forKey: key) else { return .none }
            return .restore(entry.frame)
        }

        if restoreFrames[key] == nil {
            restoreFrames[key] = RestoreEntry(pid: pid, frame: currentFrame, recordedAt: now)
            trim()
        }

        let effective = resolve(action, key: key, currentFrame: currentFrame, cyclingEnabled: cyclingEnabled, now: now)
        let index = explicitScreenIndex.flatMap { screens.indices.contains($0) ? $0 : nil }
            ?? WindowGeometry.screenIndex(for: currentFrame, in: screens)
        let visible = screens[index].visible

        switch effective {
        case .nextDisplay, .previousDisplay:
            guard screens.count > 1 else { return .none }
            let delta = effective == .nextDisplay ? 1 : -1
            let next = (index + delta + screens.count) % screens.count
            let frame = WindowGeometry.displayMoveFrame(
                currentFrame: currentFrame,
                from: visible,
                to: screens[next].visible,
                gap: gap
            )
            return .move(frame, effective: effective)
        default:
            let frame = WindowGeometry.targetFrame(action: effective, in: visible, gap: gap, currentSize: currentFrame.size)
            return .move(frame, effective: effective)
        }
    }

    /// The step of a cycling shortcut to apply: the next one when the same shortcut was
    /// pressed recently or the window has not moved since, else the first.
    func resolve(
        _ requested: WindowSnapAction,
        key: UInt32,
        currentFrame: CGRect,
        cyclingEnabled: Bool,
        now: CFAbsoluteTime
    ) -> WindowSnapAction {
        guard cyclingEnabled, let sequence = requested.cycleSequence, let first = sequence.first else {
            return requested
        }
        guard let previous = cycles[key], previous.baseAction == requested else {
            return first
        }
        let recent = now - previous.timestamp < Self.cycleInterval
        let aligned = WindowGeometry.approximatelyEqual(currentFrame, previous.appliedFrame, tolerance: Self.alignmentTolerance)
        guard recent || aligned else { return first }
        let next = (previous.stepIndex + 1) % sequence.count
        return sequence[next]
    }

    /// Remembers which step of a cycle was applied, and where the window ended up.
    mutating func record(
        requested: WindowSnapAction,
        effective: WindowSnapAction,
        key: UInt32,
        pid: pid_t,
        appliedFrame: CGRect,
        cyclingEnabled: Bool,
        now: CFAbsoluteTime
    ) {
        guard cyclingEnabled, let sequence = requested.cycleSequence,
              let index = sequence.firstIndex(of: effective) else {
            cycles.removeValue(forKey: key)
            return
        }
        cycles[key] = CycleEntry(
            pid: pid,
            baseAction: requested,
            stepIndex: index,
            appliedFrame: appliedFrame,
            timestamp: now
        )
        trim()
    }

    /// The app quit: its windows are gone.
    mutating func forget(pid: pid_t) {
        restoreFrames = restoreFrames.filter { $0.value.pid != pid }
        cycles = cycles.filter { $0.value.pid != pid }
    }

    /// Keeps entries for windows that still exist, and pid-keyed entries of running apps.
    mutating func prune(liveWindowIDs: Set<UInt32>, livePIDs: Set<pid_t>) {
        func keep(_ key: UInt32, _ pid: pid_t) -> Bool {
            if key == UInt32(bitPattern: pid) {
                return livePIDs.contains(pid)
            }
            return liveWindowIDs.contains(key)
        }
        restoreFrames = restoreFrames.filter { keep($0.key, $0.value.pid) }
        cycles = cycles.filter { keep($0.key, $0.value.pid) }
    }

    private mutating func trim() {
        if restoreFrames.count > Self.maxEntries {
            let oldest = restoreFrames.sorted { $0.value.recordedAt < $1.value.recordedAt }
                .prefix(restoreFrames.count - Self.maxEntries)
            for (key, _) in oldest {
                restoreFrames.removeValue(forKey: key)
            }
        }
        if cycles.count > Self.maxEntries {
            let oldest = cycles.sorted { $0.value.timestamp < $1.value.timestamp }
                .prefix(cycles.count - Self.maxEntries)
            for (key, _) in oldest {
                cycles.removeValue(forKey: key)
            }
        }
    }
}
