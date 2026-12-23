import CoreAudio
import Foundation
import Synchronization

// Pure decisions for per-app audio. Nothing here touches the HAL, so all of it is unit
// tested (Tests/AudioMonitorTests).

/// The process an app's tap follows and the output it plays through. A tap whose identity
/// changes is torn down and made again.
struct TapIdentity: Hashable, Sendable {
    let processObjectID: AudioObjectID
    let outputUID: String
}

struct TapRequest: Equatable, Sendable {
    let key: String
    let pid: pid_t
    let identity: TapIdentity
    let profile: AudioAppProfile
}

/// A listed app and the process its tap should follow.
struct AudioProcessCandidate: Equatable, Sendable {
    let key: String
    let process: AudioProcessSnapshot
    let bundleID: String?
}

/// Picks one process per app (A2). Several processes can share a bundle ID (helpers, a
/// relaunch that overlaps the old process). Before, whichever came first in the HAL list
/// won, so an idle process could take the tap away from the one that was playing.
enum AudioAppResolver {
    static func key(bundleID: String?, pid: pid_t) -> String {
        if let bundleID, !bundleID.isEmpty { return bundleID }
        return "pid:\(pid)"
    }

    /// One candidate per app key, in first-seen order. For each key the tap follows the
    /// process that is playing; among equals the one already tapped (so a working tap is
    /// not moved); then the first in HAL order. Being tapped is checked per process, not per
    /// key. A key whose chosen process is neither playing nor tapped is left out.
    static func resolve(
        _ processes: [AudioProcessSnapshot],
        bundleIDForPID: (pid_t) -> String?,
        tappedProcessIDs: Set<AudioObjectID>
    ) -> [AudioProcessCandidate] {
        var order: [String] = []
        var best: [String: (candidate: AudioProcessCandidate, rank: Int)] = [:]
        for process in processes {
            let bundleID = process.bundleID ?? bundleIDForPID(process.pid)
            let key = key(bundleID: bundleID, pid: process.pid)
            let rank = (process.isRunningOutput ? 2 : 0) + (tappedProcessIDs.contains(process.objectID) ? 1 : 0)
            let candidate = AudioProcessCandidate(key: key, process: process, bundleID: bundleID)
            if let current = best[key] {
                if rank > current.rank {
                    best[key] = (candidate, rank)
                }
            } else {
                order.append(key)
                best[key] = (candidate, rank)
            }
        }
        return order.compactMap { key in
            guard let entry = best[key], entry.rank > 0 else { return nil }
            return entry.candidate
        }
    }
}

/// Which taps should exist right now.
enum TapPlanner {
    /// The app's chosen output if it still exists, else the system default.
    static func outputUID(for profile: AudioAppProfile, outputUIDs: Set<String>, defaultOutputUID: String?) -> String? {
        if let custom = profile.outputDeviceUID, !custom.isEmpty, outputUIDs.contains(custom) {
            return custom
        }
        guard let defaultOutputUID, !defaultOutputUID.isEmpty else { return nil }
        return defaultOutputUID
    }

    static func desired(
        enabled: Bool,
        apps: [ActiveAudioApp],
        outputUIDs: Set<String>,
        defaultOutputUID: String?,
        backoff: TapBackoff,
        now: TimeInterval
    ) -> [String: TapRequest] {
        guard enabled else { return [:] }
        var result: [String: TapRequest] = [:]
        for app in apps where !app.profile.isDefault && result[app.id] == nil {
            guard let uid = outputUID(for: app.profile, outputUIDs: outputUIDs, defaultOutputUID: defaultOutputUID) else { continue }
            let identity = TapIdentity(processObjectID: app.processObjectID, outputUID: uid)
            guard backoff.allows(app.id, identity: identity, now: now) else { continue }
            result[app.id] = TapRequest(key: app.id, pid: app.pid, identity: identity, profile: app.profile)
        }
        return result
    }
}

enum TapDiff {
    /// Taps to tear down (gone, or following another process or output) and to create.
    static func compute(current: [String: TapIdentity], desired: [String: TapIdentity]) -> (stop: [String], start: [String]) {
        let stop = current.filter { desired[$0.key] != $0.value }.map(\.key).sorted()
        let start = desired.filter { current[$0.key] != $0.value }.map(\.key).sorted()
        return (stop, start)
    }
}

/// Per-app retry delay after a tap fails: 3 s, doubling, at most 5 minutes (§9, A1).
/// Before, a failing app was torn down and recreated on the main thread every 3 s.
struct TapBackoff: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        var identity: TapIdentity
        var failures: Int
        var retryAt: TimeInterval
    }

    static let firstDelay: TimeInterval = 3
    static let maxDelay: TimeInterval = 300

    private(set) var entries: [String: Entry] = [:]

    static func delay(afterFailures failures: Int) -> TimeInterval {
        guard failures > 0 else { return 0 }
        let doublings = Double(min(failures - 1, 16))
        return min(firstDelay * pow(2, doublings), maxDelay)
    }

    /// A different process or output is a new situation and may be tried at once.
    func allows(_ key: String, identity: TapIdentity, now: TimeInterval) -> Bool {
        guard let entry = entries[key], entry.identity == identity else { return true }
        return now >= entry.retryAt
    }

    /// Returns the delay before the next attempt.
    @discardableResult
    mutating func recordFailure(_ key: String, identity: TapIdentity, now: TimeInterval) -> TimeInterval {
        var entry = entries[key] ?? Entry(identity: identity, failures: 0, retryAt: now)
        if entry.identity != identity {
            entry = Entry(identity: identity, failures: 0, retryAt: now)
        }
        entry.failures += 1
        let delay = Self.delay(afterFailures: entry.failures)
        entry.retryAt = now + delay
        entries[key] = entry
        return delay
    }

    /// The tap was confirmed to work (or the app is simply idle): forget its failures.
    mutating func recordHealthy(_ key: String) {
        entries[key] = nil
    }

    func failures(for key: String) -> Int {
        entries[key]?.failures ?? 0
    }

    var maxFailures: Int {
        entries.values.map(\.failures).max() ?? 0
    }

    mutating func prune(keeping keys: Set<String>) {
        entries = entries.filter { keys.contains($0.key) }
    }

    mutating func reset() {
        entries.removeAll()
    }
}

/// Why a tap did not work (A3). Only the permission status means System Audio Recording is
/// blocked; before, every failure (a process that just exited, an output that vanished)
/// was shown as a missing permission.
enum TapFailureKind: Equatable, Sendable {
    case permissionDenied
    case processGone
    case deviceUnavailable
    /// Created, but the IO proc never ran.
    case notRunning
    /// The IO proc ran, but only silence came through while the app was playing, and no
    /// tap has heard anything since the module started.
    case silent
    case other(OSStatus?)

    static func classify(_ status: OSStatus) -> TapFailureKind {
        switch status {
        case kAudioDevicePermissionsError, OSStatus(EPERM), OSStatus(EACCES):
            return .permissionDenied
        case kAudioHardwareBadObjectError:
            return .processGone
        case kAudioHardwareBadDeviceError, kAudioHardwareBadStreamError, kAudioHardwareNotRunningError, kAudioHardwareNotReadyError:
            return .deviceUnavailable
        default:
            return .other(status)
        }
    }

    static func classify(_ error: ProcessTapError) -> TapFailureKind {
        guard let status = error.status else { return .other(nil) }
        return classify(status)
    }

    /// Short text for the app's row in settings.
    var message: String {
        switch self {
        case .permissionDenied: return String(localized: "System Audio Recording isn't allowed.")
        case .processGone: return String(localized: "The app's audio process went away. Retrying.")
        case .deviceUnavailable: return String(localized: "The output device isn't available. Retrying.")
        case .notRunning: return String(localized: "The output device didn't start. Retrying later.")
        case .silent: return String(localized: "No sound came through, so the app was left as is. Retrying later.")
        case .other(let status?): return String(localized: "Core Audio error \(status). Retrying later.")
        case .other(nil): return String(localized: "Per-app audio couldn't start. Retrying later.")
        }
    }
}

enum TapCheckVerdict: Equatable, Sendable {
    /// Sound came through: capture works.
    case working
    /// Nothing to judge: the app is not playing, is muted, or another tap already proved
    /// that capture works, so silence is just silence (a paused video).
    case idle
    case checkAgain
    case failed(TapFailureKind)
}

/// Looks at a new tap's telemetry (A3). Silence alone never marks capture as blocked: the
/// app must be playing and unmuted, the IO proc must have run for the whole window, no tap
/// may have heard anything yet, and it must still be silent on the second look. A tap that
/// fails this check is removed so the app is not left muted (`.mutedWhenTapped`).
enum TapCheck {
    static let minimumCallbacks: UInt64 = 15
    static let firstDelay: Duration = .milliseconds(1600)
    static let secondDelay: Duration = .milliseconds(4400)

    static func evaluate(
        callbacks: UInt64,
        nonSilentCallbacks: UInt64,
        appIsPlaying: Bool,
        appIsMuted: Bool,
        captureHasWorked: Bool,
        isLastCheck: Bool
    ) -> TapCheckVerdict {
        if nonSilentCallbacks > 0 { return .working }
        if callbacks == 0 { return isLastCheck ? .failed(.notRunning) : .checkAgain }
        if !appIsPlaying || appIsMuted || captureHasWorked { return .idle }
        if callbacks <= minimumCallbacks { return isLastCheck ? .idle : .checkAgain }
        return isLastCheck ? .failed(.silent) : .checkAgain
    }
}

/// The latest value written by the main actor, taken by a coalesced job on the work queue.
/// `rt.blocking(coalesce:)` runs the first queued body and drops later ones, so setters
/// put their value here and the job reads the newest one when it runs.
final class LatestValue<Value: Sendable>: Sendable {
    private let slot = Mutex<Value?>(nil)

    init() {}

    func set(_ value: Value) {
        slot.withLock { $0 = value }
    }

    func take() -> Value? {
        slot.withLock { value -> Value? in
            let current = value
            value = nil
            return current
        }
    }
}
