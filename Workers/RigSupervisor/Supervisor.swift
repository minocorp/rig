import AppKit
import Foundation
import os
import RecoveryKit
import RigIPC

/// Every decision is logged at `.notice` or above so `log show --predicate
/// 'subsystem == "ai.minocorp.rig" AND category == "supervisor"'` can check each E2E row.
let log = Logger(subsystem: "ai.minocorp.rig", category: "supervisor")

/// Watches running Rig processes, tells clean quits from crashes, reverts persistent
/// effects, records and attributes crashes, and relaunches (§2). All state lives on the
/// main queue. The supervisor stays only while a Rig it watches is alive or being
/// recovered, then exits; launchd starts it again on the next connection.
@MainActor
final class Supervisor {
    @MainActor
    private final class Session {
        let pid: pid_t
        let build: String
        let helloAt: Date
        var goodbye: RigSupervisorGoodbyeReason?
        var source: (any DispatchSourceProcess)?

        init(pid: pid_t, build: String, helloAt: Date) {
            self.pid = pid
            self.build = build
            self.helloAt = helloAt
        }
    }

    private enum Outcome {
        case crash(URL, CrashReport)
        case jetsam(URL)
        case noReport
    }

    /// How long to wait for ReportCrash: usually under a second, up to about 10 s for the
    /// first crash after boot [VM].
    static let reportWait: TimeInterval = 30
    static let pollInterval: TimeInterval = 0.2
    static let idleGrace: TimeInterval = 5
    static let relaunchHelloWait: TimeInterval = 60
    static let startupGrace: TimeInterval = 3
    /// How often an idle supervisor holding an unwritable ledger tries to write it again.
    static let unsavedLedgerRetry: TimeInterval = 60

    let env: SupervisorEnvironment
    private let policy = RecoveryPolicy.standard
    private let ledgerFile: CrashLedgerFile
    private var sessions: [pid_t: Session] = [:]
    private var analyses = 0
    private var pendingRelaunch: DispatchWorkItem?
    private var idleExit: DispatchWorkItem?
    private var exiting = false
    /// A Rig said hello or goodbye since this supervisor started, so it was not started at
    /// login and `startupCheck` must not open Rig.
    private var heardFromRig = false
    /// Logged once: the supervisor stays because the ledger lives only in memory.
    private var stayingForLedger = false

    init(env: SupervisorEnvironment) {
        self.env = env
        self.ledgerFile = CrashLedgerFile(url: env.paths.crashLedger)
    }

    // MARK: Startup

    func start() {
        log.notice("supervisor started: build \(self.env.build, privacy: .public), pid \(getpid()), app \(self.env.appURL.path, privacy: .public)")
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.startupGrace) {
            // rig-allow: assume-isolated dispatched to the main queue
            MainActor.assumeIsolated { self.startupCheck() }
        }
    }

    /// Launched at login (RunAtLoad) or when registered, nobody has said hello yet. Open
    /// Rig if the policy asks for it at login; otherwise get out of the way (§2.1).
    private func startupCheck() {
        guard sessions.isEmpty, analyses == 0, pendingRelaunch == nil else { return }
        let launchAtLogin = SupervisorPolicyStore.load(env.paths.supervisorPolicy).launchAtLogin
        switch SupervisorStartupAction.decide(heardFromRig: heardFromRig, rigRunning: isRigRunning(except: nil), launchAtLogin: launchAtLogin) {
        case .waitForHello:
            log.notice("Rig is running but has not said hello yet; waiting")
            scheduleIdleExit(after: Self.relaunchHelloWait)
        case .exit:
            if heardFromRig {
                exitWhenLedgerSaved("Rig quit since this supervisor started on demand; not opening it; exiting")
            } else {
                exitWhenLedgerSaved("launch at login is off and Rig is not running; exiting")
            }
        case .openRig:
            log.notice("launch at login is on; opening Rig")
            open(arguments: [], activates: false) { [weak self] in
                self?.scheduleIdleExit(after: Self.relaunchHelloWait)
            }
        }
    }

    // MARK: XPC requests

    func hello(pid: pid_t, claimedPID: Int32, build: String) -> RigSupervisorHelloReply {
        heardFromRig = true
        guard build == env.build else {
            log.notice("hello from pid \(pid) with build \(build, privacy: .public), supervisor is build \(self.env.build, privacy: .public): replying and exiting so launchd starts the current binary")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                // rig-allow: assume-isolated dispatched to the main queue
                MainActor.assumeIsolated { self.exitNow() }
            }
            return RigSupervisorHelloReply(versionMatches: false, supervisorBuild: env.build)
        }
        if claimedPID != pid {
            log.error("hello claims pid \(claimedPID) but the connection is pid \(pid); watching \(pid)")
        }
        if sessions[pid] == nil {
            watch(pid: pid, build: build)
        }
        idleExit?.cancel()
        idleExit = nil
        if let pending = pendingRelaunch {
            pending.cancel()
            pendingRelaunch = nil
            log.notice("Rig came back on its own (pid \(pid)); cancelled the pending relaunch")
        }

        let ledger = ledgerFile.load()
        let state = policy.effectiveState(of: ledger, build: build)
        let quarantined = state.quarantined.values
            .sorted { $0.module < $1.module }
            .map { RigSupervisorQuarantine(moduleID: $0.module, crashCount: $0.crashCount, lastCrashAt: $0.lastCrashAt, build: $0.build) }
        let recovery = state.lastRecovery.map {
            RigSupervisorRecovery(crashID: $0.crashID, moduleID: $0.module, confidence: $0.confidence.rawValue, exitedAt: $0.exitedAt, relaunchedAt: $0.relaunchedAt)
        }
        log.notice("hello from pid \(pid) build \(build, privacy: .public): quarantined [\(quarantined.map(\.moduleID).joined(separator: ","), privacy: .public)], safe mode \(state.safeMode != nil)")
        return RigSupervisorHelloReply(
            versionMatches: true,
            supervisorBuild: env.build,
            quarantined: quarantined,
            safeMode: state.safeMode != nil,
            safeModeReason: state.safeMode?.reason.rawValue,
            lastRecovery: recovery
        )
    }

    func goodbye(pid: pid_t, reason: String) -> Bool {
        heardFromRig = true
        guard let session = sessions[pid] else {
            log.error("goodbye from pid \(pid), which never said hello")
            return false
        }
        let parsed = RigSupervisorGoodbyeReason(rawValue: reason) ?? .userQuit
        session.goodbye = parsed
        log.notice("goodbye from pid \(pid): \(parsed.rawValue, privacy: .public)")
        return true
    }

    func clearQuarantine(moduleID: String) -> Bool {
        var ledger = ledgerFile.load()
        policy.clearQuarantine(moduleID, in: &ledger, at: Date())
        let saved = save(ledger)
        log.notice("quarantine of \(moduleID, privacy: .public) cleared by the user")
        return saved
    }

    func exitSafeMode() -> Bool {
        var ledger = ledgerFile.load()
        policy.exitSafeMode(in: &ledger, at: Date())
        let saved = save(ledger)
        log.notice("safe mode cleared by the user")
        return saved
    }

    // MARK: Exit detection

    /// NOTE_EXIT through a dispatch process source (kqueue EVFILT_PROC) is the trigger;
    /// XPC invalidation arrives a few ms earlier but is only a hint (§2.2).
    private func watch(pid: pid_t, build: String) {
        let session = Session(pid: pid, build: build, helloAt: Date())
        sessions[pid] = session
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in
            // rig-allow: assume-isolated the source delivers on the main queue
            MainActor.assumeIsolated { self?.processExited(pid) }
        }
        session.source = source
        source.resume()
        log.notice("watching pid \(pid) (build \(build, privacy: .public))")
        // The process may have died before the source was armed.
        if kill(pid, 0) != 0, errno == ESRCH {
            processExited(pid)
        }
    }

    private func processExited(_ pid: pid_t) {
        guard let session = sessions.removeValue(forKey: pid) else { return }
        session.source?.cancel()
        session.source = nil
        let exitedAt = Date()

        if let reason = session.goodbye {
            log.notice("pid \(pid) exited cleanly (\(reason.rawValue, privacy: .public)); no relaunch")
            scheduleIdleExit(after: Self.idleGrace)
            return
        }

        log.notice("pid \(pid) exited without goodbye; reverting persistent effects and waiting up to \(Int(Self.reportWait)) s for a crash report")
        revertEffects(afterExitOf: pid)
        analyses += 1
        poll(session: session, exitedAt: exitedAt)
    }

    /// Undoes user-level persistent effects right away (§5.2), before any relaunch, unless
    /// another Rig is already running and owns the journal again.
    private func revertEffects(afterExitOf pid: pid_t) {
        if !sessions.isEmpty || isRigRunning(except: pid) {
            log.notice("another Rig is running; leaving persistent effects to its boot reconcile")
            return
        }
        let reports = EffectReverter.revertJournal(at: env.paths.effectsJournal, backend: SupervisorEffectsBackend())
        if reports.isEmpty {
            log.notice("no persistent effects to revert")
        }
        for report in reports {
            if report.reverted {
                log.notice("reverted \(report.effect.description, privacy: .public) held by \(report.owner, privacy: .public)")
            } else {
                log.error("could not revert \(report.effect.description, privacy: .public) held by \(report.owner, privacy: .public); kept in the journal")
            }
        }
    }

    private func poll(session: Session, exitedAt: Date) {
        let notBefore = exitedAt.addingTimeInterval(-10)
        if let found = env.locator.findCrashReport(pid: session.pid, notBefore: notBefore) {
            finish(session: session, exitedAt: exitedAt, outcome: .crash(found.url, found.report))
            return
        }
        if let jetsam = env.locator.findJetsamEvent(pid: session.pid, notBefore: notBefore) {
            finish(session: session, exitedAt: exitedAt, outcome: .jetsam(jetsam))
            return
        }
        if Date().timeIntervalSince(exitedAt) >= Self.reportWait {
            finish(session: session, exitedAt: exitedAt, outcome: .noReport)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pollInterval) {
            // rig-allow: assume-isolated dispatched to the main queue
            MainActor.assumeIsolated { self.poll(session: session, exitedAt: exitedAt) }
        }
    }

    private func finish(session: Session, exitedAt: Date, outcome: Outcome) {
        defer {
            analyses -= 1
            scheduleIdleExit(after: Self.idleGrace)
        }
        let pid = session.pid
        let uptime = exitedAt.timeIntervalSince(session.helloAt)
        let record: CrashRecord
        switch outcome {
        case .crash(let url, let report):
            let map = CrashAttributionMap.load(from: env.attributionMapURL)
            if map == nil {
                log.error("no readable \(CrashAttributionMap.fileName, privacy: .public) in the app; attributing by queue labels only")
            } else if let map, !report.images.contains(where: { $0.uuid == map.normalizedUUID }) {
                log.notice("the attribution map UUID \(map.uuid, privacy: .public) is not in the report; attributing by queue labels only")
            }
            let attribution = CrashAttributor.attribute(report, map: map)
            let copy = DiagnosticsArchive.store(report: url, in: env.paths.diagnostics)
            record = .crash(report: report, attribution: attribution, exitedAt: exitedAt, fallbackBuild: session.build, pid: pid, reportFile: copy)
            let waited = String(format: "%.1f", Date().timeIntervalSince(exitedAt))
            log.notice("pid \(pid) crashed: \(report.exceptionType ?? "?", privacy: .public) \(report.signal ?? "?", privacy: .public), report \(url.lastPathComponent, privacy: .public) after \(waited, privacy: .public) s")
            log.notice("crash \(record.id, privacy: .public) attributed to \(attribution.module, privacy: .public) (confidence \(attribution.confidence.rawValue, privacy: .public), evidence \(attribution.evidence.rawValue, privacy: .public), thread \(attribution.queue ?? "-", privacy: .public))")
        case .jetsam(let url):
            record = .withoutReport(kind: .jetsam, exitedAt: exitedAt, build: session.build, pid: pid, uptimeSec: uptime)
            log.notice("pid \(pid) was ended for memory (\(url.lastPathComponent, privacy: .public)); recorded as jetsam")
        case .noReport:
            record = .withoutReport(kind: .killed, exitedAt: exitedAt, build: session.build, pid: pid, uptimeSec: uptime)
            log.notice("pid \(pid) left no crash report in \(Int(Self.reportWait)) s (kill -9, Force Quit or Activity Monitor); recorded as killed, no relaunch")
        }

        var ledger = ledgerFile.load()
        let decision = policy.apply(record, to: &ledger)
        if let quarantined = decision.quarantined {
            log.notice("quarantined \(quarantined.module, privacy: .public) for build \(quarantined.build, privacy: .public) after \(quarantined.crashCount) crashes in 24 h")
        }
        if let safeMode = decision.enteredSafeMode {
            log.notice("the next launch starts in safe mode (\(safeMode.reason.rawValue, privacy: .public))")
        }
        if decision.stoppedRelaunching {
            log.error("stopped relaunching: \(decision.recentExits) unclean exits in 10 minutes")
        }
        _ = save(ledger)

        guard decision.relaunch, let delay = decision.relaunchDelay else { return }
        scheduleRelaunch(record: record, exitedAt: exitedAt, delay: delay, recentExits: decision.recentExits)
    }

    // MARK: Relaunch

    private func scheduleRelaunch(record: CrashRecord, exitedAt: Date, delay: TimeInterval, recentExits: Int) {
        let wait = max(0, exitedAt.addingTimeInterval(delay).timeIntervalSinceNow)
        log.notice("relaunching Rig in \(String(format: "%.1f", wait), privacy: .public) s (backoff \(Int(delay)) s after exit \(recentExits) in 10 minutes)")
        pendingRelaunch?.cancel()
        let item = DispatchWorkItem {
            // rig-allow: assume-isolated dispatched to the main queue
            MainActor.assumeIsolated { self.relaunch(record: record, exitedAt: exitedAt) }
        }
        pendingRelaunch = item
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: item)
    }

    private func relaunch(record: CrashRecord, exitedAt: Date) {
        pendingRelaunch = nil
        guard sessions.isEmpty, !isRigRunning(except: nil) else {
            log.notice("Rig is already running; skipping the relaunch")
            scheduleIdleExit(after: Self.idleGrace)
            return
        }
        var ledger = ledgerFile.load()
        ledger.lastRecovery = RecoveryNote(crashID: record.id, module: record.module, confidence: record.confidence, exitedAt: exitedAt, relaunchedAt: Date())
        _ = save(ledger)
        open(arguments: ["--recovered", record.id], activates: false) { [weak self] in
            self?.scheduleIdleExit(after: Self.relaunchHelloWait)
        }
    }

    /// `NSWorkspace.openApplication` from this agent: Rig runs as an accessory app with
    /// launchd as its parent and itself as the responsible process [VM].
    private func open(arguments: [String], activates: Bool, then: @escaping @MainActor () -> Void) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activates
        configuration.arguments = arguments
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        let appURL = env.appURL
        NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { app, error in
            let pid = app?.processIdentifier
            let message = error?.localizedDescription
            DispatchQueue.main.async {
                if let message {
                    log.error("could not open Rig: \(message, privacy: .public)")
                } else {
                    log.notice("opened Rig as pid \(pid ?? -1) with arguments [\(arguments.joined(separator: " "), privacy: .public)]")
                }
                // rig-allow: assume-isolated dispatched to the main queue
                MainActor.assumeIsolated { then() }
            }
        }
    }

    // MARK: Lifetime

    private func scheduleIdleExit(after delay: TimeInterval) {
        guard sessions.isEmpty, analyses == 0, pendingRelaunch == nil else { return }
        idleExit?.cancel()
        let item = DispatchWorkItem {
            // rig-allow: assume-isolated dispatched to the main queue
            MainActor.assumeIsolated {
                guard self.sessions.isEmpty, self.analyses == 0, self.pendingRelaunch == nil else { return }
                self.exitWhenLedgerSaved("no Rig to watch; exiting")
            }
        }
        idleExit = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// Exits only once the crash ledger is on disk. A ledger that could not be written lives
    /// only in this process; exiting would let the next launch start outside safe mode and
    /// count its crashes from zero, so the relaunch stop would never hold for long.
    private func exitWhenLedgerSaved(_ message: String) {
        guard ledgerFile.flush() else {
            if !stayingForLedger {
                stayingForLedger = true
                log.error("the crash ledger cannot be written; staying so the relaunch stop, quarantine and safe mode still apply; retrying every \(Int(Self.unsavedLedgerRetry)) s")
            }
            scheduleIdleExit(after: Self.unsavedLedgerRetry)
            return
        }
        if stayingForLedger {
            stayingForLedger = false
            log.notice("wrote the crash ledger kept in memory")
        }
        log.notice("\(message, privacy: .public)")
        exitNow()
    }

    private func exitNow() {
        guard !exiting else { return }
        exiting = true
        exit(0)
    }

    private func isRigRunning(except pid: pid_t?) -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: RigXPCServiceName.appBundleID)
            .contains { !$0.isTerminated && $0.processIdentifier != pid }
    }

    @discardableResult
    private func save(_ ledger: CrashLedger) -> Bool {
        do {
            try ledgerFile.save(ledger)
            return true
        } catch {
            log.error("could not write the crash ledger: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
