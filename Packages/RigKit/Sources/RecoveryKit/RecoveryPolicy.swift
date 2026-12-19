import Foundation

/// What recovery applies at launch: modules to keep off and whether to start in safe mode.
public struct EffectiveRecoveryState: Sendable, Equatable {
    public var quarantined: [String: QuarantineEntry]
    public var safeMode: SafeModeEntry?
    public var lastRecovery: RecoveryNote?

    public init(quarantined: [String: QuarantineEntry] = [:], safeMode: SafeModeEntry? = nil, lastRecovery: RecoveryNote? = nil) {
        self.quarantined = quarantined
        self.safeMode = safeMode
        self.lastRecovery = lastRecovery
    }
}

/// The relaunch, quarantine and safe mode rules (§2.2, §2.4). Pure: it only edits the
/// ledger value it is given.
public struct RecoveryPolicy: Sendable, Equatable {
    /// Same module, same build, this many crashes within `quarantineWindow`.
    public var quarantineCrashes = 2
    public var quarantineWindow: TimeInterval = 24 * 60 * 60
    /// `core` or `unknown` crashes within `safeModeWindow`.
    public var safeModeCrashes = 3
    public var safeModeWindow: TimeInterval = 10 * 60
    /// Unclean exits within `relaunchStopWindow` after which relaunching stops.
    public var relaunchStopExits = 5
    public var relaunchStopWindow: TimeInterval = 10 * 60
    /// Relaunch delay after the 1st, 2nd and later exits in the window, from the exit time.
    public var backoff: [TimeInterval] = [2, 10, 60]

    public init() {}

    public static let standard = RecoveryPolicy()

    public struct Decision: Sendable, Equatable {
        public var relaunch: Bool
        /// Seconds after the exit; nil when not relaunching.
        public var relaunchDelay: TimeInterval?
        /// Set when this exit put the module in quarantine.
        public var quarantined: QuarantineEntry?
        public var enteredSafeMode: SafeModeEntry?
        public var stoppedRelaunching: Bool
        /// Relaunchable exits in the window, this one included.
        public var recentExits: Int
    }

    /// Records an unclean exit and decides what follows.
    ///
    /// - Killed exits (no report) are recorded but never relaunched, and do not count
    ///   toward the relaunch stop: the user ended Rig on purpose.
    /// - Crashes and jetsam exits are relaunched after 2 s, 10 s, then 60 s, until the 5th
    ///   in 10 minutes; that one stops relaunching and turns on safe mode for the next launch.
    /// - A crash blamed on a module counts toward its quarantine (same build, 24 h). A crash
    ///   blamed on `core` or `unknown` counts toward safe mode (10 minutes).
    public func apply(_ record: CrashRecord, to ledger: inout CrashLedger) -> Decision {
        ledger.append(record)
        let now = record.time
        var decision = Decision(relaunch: false, relaunchDelay: nil, quarantined: nil, enteredSafeMode: nil, stoppedRelaunching: false, recentExits: 0)

        if record.kind != .killed {
            let recent = ledger.records.filter { other in
                other.kind != .killed
                    && within(other.time, of: now, window: relaunchStopWindow)
                    && after(other.time, ledger.safeModeClearedAt)
            }
            decision.recentExits = recent.count
            if recent.count >= relaunchStopExits {
                decision.stoppedRelaunching = true
                if ledger.safeMode == nil {
                    let entry = SafeModeEntry(since: now, reason: .relaunchStopped, crashIDs: recent.map(\.id))
                    ledger.safeMode = entry
                    decision.enteredSafeMode = entry
                }
            } else {
                decision.relaunch = true
                let step = max(0, min(recent.count - 1, backoff.count - 1))
                decision.relaunchDelay = backoff.isEmpty ? 0 : backoff[step]
            }
        }

        guard record.kind == .crash else { return decision }

        if CrashCulprit.isModule(record.module) {
            let module = record.module
            let crashes = ledger.records.filter { other in
                other.kind == .crash
                    && other.module == module
                    && other.build == record.build
                    && within(other.time, of: now, window: quarantineWindow)
                    && after(other.time, ledger.quarantineClearedAt[module])
            }
            if crashes.count >= quarantineCrashes {
                let existing = ledger.quarantine[module]
                let since = existing?.build == record.build ? (existing?.since ?? now) : now
                let entry = QuarantineEntry(
                    module: module,
                    build: record.build,
                    since: since,
                    crashCount: crashes.count,
                    lastCrashAt: now,
                    lastCrashID: record.id
                )
                ledger.quarantine[module] = entry
                decision.quarantined = entry
            }
        } else {
            let crashes = ledger.records.filter { other in
                other.kind == .crash
                    && !CrashCulprit.isModule(other.module)
                    && within(other.time, of: now, window: safeModeWindow)
                    && after(other.time, ledger.safeModeClearedAt)
            }
            if crashes.count >= safeModeCrashes, ledger.safeMode == nil {
                let entry = SafeModeEntry(since: now, reason: .repeatedCoreCrashes, crashIDs: crashes.map(\.id))
                ledger.safeMode = entry
                decision.enteredSafeMode = entry
            }
        }
        return decision
    }

    /// What a launch of `build` should apply. Quarantine belongs to the build it was
    /// decided in: an update lifts it, since the module may be fixed (§2.4).
    public func effectiveState(of ledger: CrashLedger, build: String) -> EffectiveRecoveryState {
        EffectiveRecoveryState(
            quarantined: ledger.quarantine.filter { $0.value.build == build },
            safeMode: ledger.safeMode,
            lastRecovery: ledger.lastRecovery
        )
    }

    /// The user turned a quarantined module back on. Crashes before now stop counting.
    public func clearQuarantine(_ module: String, in ledger: inout CrashLedger, at date: Date) {
        ledger.quarantine[module] = nil
        ledger.quarantineClearedAt[module] = date
    }

    /// The user left safe mode. Exits before now stop counting.
    public func exitSafeMode(in ledger: inout CrashLedger, at date: Date) {
        ledger.safeMode = nil
        ledger.safeModeClearedAt = date
    }

    private func within(_ time: Date, of now: Date, window: TimeInterval) -> Bool {
        let age = now.timeIntervalSince(time)
        return age >= 0 && age <= window
    }

    private func after(_ time: Date, _ cutoff: Date?) -> Bool {
        guard let cutoff else { return true }
        return time > cutoff
    }
}
