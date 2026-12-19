import CoreGraphics
import Foundation

/// When apps were activated and windows focused, for the switcher's order. Bounded by what
/// still exists (§9, W7): entries for quit apps and closed windows are pruned, and the
/// window map never grows past `maxWindows` even if pruning cannot run.
struct SwitcherHistory: Sendable, Equatable {
    static let maxWindows = 512

    private(set) var appLastActivated: [pid_t: CFAbsoluteTime] = [:]
    private(set) var windowLastFocused: [CGWindowID: CFAbsoluteTime] = [:]

    mutating func appActivated(_ pid: pid_t, at time: CFAbsoluteTime) {
        guard pid > 0 else { return }
        appLastActivated[pid] = time
    }

    mutating func appTerminated(_ pid: pid_t) {
        appLastActivated.removeValue(forKey: pid)
    }

    mutating func windowFocused(_ windowID: CGWindowID?, at time: CFAbsoluteTime) {
        guard let windowID, windowID != kCGNullWindowID else { return }
        windowLastFocused[windowID] = time
        if windowLastFocused.count > Self.maxWindows {
            let oldest = windowLastFocused.sorted { $0.value < $1.value }.prefix(windowLastFocused.count - Self.maxWindows)
            for (key, _) in oldest {
                windowLastFocused.removeValue(forKey: key)
            }
        }
    }

    /// Drops apps that are no longer running and, when the window list could be read,
    /// windows that no longer exist. A nil window list prunes nothing.
    mutating func prune(liveWindowIDs: Set<CGWindowID>?, livePIDs: Set<pid_t>) {
        appLastActivated = appLastActivated.filter { livePIDs.contains($0.key) }
        if let liveWindowIDs {
            windowLastFocused = windowLastFocused.filter { liveWindowIDs.contains($0.key) }
        }
    }
}
