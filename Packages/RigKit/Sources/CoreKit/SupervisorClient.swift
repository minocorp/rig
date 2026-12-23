import Foundation
import os
import ServiceManagement
import Synchronization

/// The parts of `SMAppService` the login item migration uses, so tests can fake them.
public protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemService {}

/// The supervisor LaunchAgent as a login item (§2.1, §13). Login launch lives in
/// `runtime/supervisor-policy.json` and is carried out by the supervisor, so Rig has one
/// background item instead of two.
public enum SupervisorAgent {
    private static let log = RigLog.logger("supervisor-client")

    public static var service: SMAppService {
        SMAppService.agent(plistName: RigXPCServiceName.supervisorPlist)
    }

    /// `notFound` (never registered) and `notRegistered` both mean "off" [VM].
    public static var status: SMAppService.Status { service.status }

    /// The first time this app bundle runs with a supervisor, register the agent and move
    /// launch at login off `SMAppService.mainApp` (§13). Later runs never register on
    /// their own; only the user's toggles do. Returns true when it migrated now.
    ///
    /// The old login item is removed only once the agent is enabled: if registering fails
    /// or needs approval, Rig keeps opening at login the old way instead of not at all.
    @discardableResult
    public static func migrateIfNeeded(
        paths: RigPaths = .standard,
        appPath: String = Bundle.main.bundlePath,
        mainApp: any LoginItemService = SMAppService.mainApp,
        agent: any LoginItemService = SupervisorAgent.service
    ) -> Bool {
        var policy = SupervisorPolicyStore.load(paths.supervisorPolicy)
        guard !policy.migratedAppPaths.contains(appPath) else { return false }

        if agent.status != .enabled {
            do {
                try agent.register()
                log.notice("registered the supervisor agent (first run of this app)")
            } catch {
                log.error("could not register the supervisor agent: \(error.localizedDescription, privacy: .public)")
            }
        }
        let moved = retireMainAppLoginItem(&policy, mainApp: mainApp, agent: agent)
        policy.migratedAppPaths.append(appPath)
        policy.agentMigratedAt = Date()
        policy.migratedFromMainApp = moved
        save(policy, paths: paths)
        return true
    }

    /// Hands login launch from an `SMAppService.mainApp` login item to the agent, once the
    /// agent is enabled. Returns true when it removed the old item.
    private static func retireMainAppLoginItem(_ policy: inout SupervisorPolicy, mainApp: any LoginItemService, agent: any LoginItemService) -> Bool {
        guard mainApp.status == .enabled else { return false }
        guard agent.status == .enabled else {
            log.error("the supervisor agent is not enabled (\(String(describing: agent.status), privacy: .public)); keeping the old login item")
            return false
        }
        do {
            try mainApp.unregister()
            policy.launchAtLogin = true
            return true
        } catch {
            log.error("could not unregister the old login item: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Keeps the policy file and the user setting in step at launch. A migration that found
    /// the old login item wins over a config that says off; otherwise the config decides.
    /// Returns the value the config should have.
    public static func syncLaunchAtLogin(configValue: Bool, paths: RigPaths = .standard) -> Bool {
        var policy = SupervisorPolicyStore.load(paths.supervisorPolicy)
        if policy.migratedFromMainApp == true, policy.launchAtLogin, !configValue {
            policy.migratedFromMainApp = false
            save(policy, paths: paths)
            return true
        }
        if policy.launchAtLogin != configValue || policy.migratedFromMainApp == true {
            policy.launchAtLogin = configValue
            policy.migratedFromMainApp = false
            save(policy, paths: paths)
        }
        return configValue
    }

    /// The "Open at login" toggle. It never turns automatic recovery on by itself: the
    /// agent opens Rig at login when it is enabled, and a plain login item does otherwise
    /// (`reconcileLoginItems`).
    public static func setLaunchAtLogin(
        _ enabled: Bool,
        paths: RigPaths = .standard,
        mainApp: any LoginItemService = SMAppService.mainApp,
        agent: any LoginItemService = SupervisorAgent.service
    ) throws {
        var policy = SupervisorPolicyStore.load(paths.supervisorPolicy)
        policy.launchAtLogin = enabled
        try SupervisorPolicyStore.save(policy, to: paths.supervisorPolicy)
        try reconcileLoginItems(launchAtLogin: enabled, mainApp: mainApp, agent: agent)
    }

    /// Keeps one way of opening Rig at login while the setting is on (§13): the agent when it
    /// is enabled, otherwise an `SMAppService.mainApp` login item. Without the fallback,
    /// turning automatic recovery off (in Settings or under Allow in the Background) would
    /// also end Open at login without saying so. A login item the user switched off in
    /// System Settings (`requiresApproval`) is left alone.
    public static func reconcileLoginItems(
        launchAtLogin: Bool,
        mainApp: any LoginItemService = SMAppService.mainApp,
        agent: any LoginItemService = SupervisorAgent.service
    ) throws {
        let useMainApp = launchAtLogin && agent.status != .enabled
        switch (useMainApp, mainApp.status) {
        case (true, .notRegistered), (true, .notFound):
            try mainApp.register()
            log.notice("Rig opens at login through a login item while the supervisor agent is off")
        case (false, .enabled):
            try mainApp.unregister()
        default:
            break
        }
    }

    private static func save(_ policy: SupervisorPolicy, paths: RigPaths) {
        do {
            try SupervisorPolicyStore.save(policy, to: paths.supervisorPolicy)
        } catch {
            log.error("could not write the supervisor policy: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// The app's side of RigSupervisor (§2): `hello` at launch before any module starts,
/// `goodbye` before a deliberate quit, and the recovery state for ModuleHost. Without a
/// supervisor (not registered, turned off in Login Items, not answering) the app reads
/// the crash ledger itself, so quarantine and safe mode still apply.
public final class SupervisorClient: RecoveryStateProvider, Sendable {
    private struct State {
        var connected = false
        var autoRecovery: AutoRecoveryStatus = .unknown
        /// The supervisor is about to exit on purpose (version mismatch, unregister).
        var expectingExit = false
        var reconnecting = false
        var onAutoRecoveryChange: (@Sendable (AutoRecoveryStatus) -> Void)?
    }

    private static let log = RigLog.logger("supervisor-client")

    private let paths: RigPaths
    private let build: String
    private let pid: Int32
    private let policy = RecoveryPolicy.standard
    private let state = Mutex(State())
    private let client = Mutex<XPCClient<any RigSupervisorProtocol>?>(nil)

    public init(
        paths: RigPaths = .standard,
        build: String = SystemEffects.currentBuild,
        pid: Int32 = ProcessInfo.processInfo.processIdentifier
    ) {
        self.paths = paths
        self.build = build
        self.pid = pid
    }

    public var autoRecovery: AutoRecoveryStatus {
        state.withLock { $0.autoRecovery }
    }

    /// Called whenever the auto-recovery status changes after launch (for example, the
    /// user turned the agent off in System Settings).
    public func setAutoRecoveryHandler(_ handler: @escaping @Sendable (AutoRecoveryStatus) -> Void) {
        state.withLock { $0.onAutoRecoveryChange = handler }
    }

    public func ledger() -> CrashLedger {
        CrashLedgerStore.load(paths.crashLedger)
    }

    // MARK: RecoveryStateProvider

    public func loadRecoveryState() async -> RecoveryState {
        if state.withLock({ $0.connected }) {
            return stateFromLedger(autoRecovery: autoRecovery)
        }
        SupervisorAgent.migrateIfNeeded(paths: paths)
        return await connect()
    }

    public func clearQuarantine(moduleID: String) async {
        if state.withLock({ $0.connected }) {
            let done: Bool? = try? await currentClient().call("clearQuarantine", policy: .unlimited) { proxy, reply in
                proxy.clearQuarantine(moduleID: moduleID) { reply($0) }
            }
            if done == true { return }
        }
        // No supervisor: the app is the only writer.
        var ledger = CrashLedgerStore.load(paths.crashLedger)
        policy.clearQuarantine(moduleID, in: &ledger, at: Date())
        try? CrashLedgerStore.save(ledger, to: paths.crashLedger)
    }

    public func exitSafeMode() async {
        if state.withLock({ $0.connected }) {
            let done: Bool? = try? await currentClient().call("exitSafeMode", policy: .unlimited) { proxy, reply in
                proxy.exitSafeMode { reply($0) }
            }
            if done == true { return }
        }
        var ledger = CrashLedgerStore.load(paths.crashLedger)
        policy.exitSafeMode(in: &ledger, at: Date())
        try? CrashLedgerStore.save(ledger, to: paths.crashLedger)
    }

    // MARK: Quitting

    /// Tells the supervisor this quit is deliberate, so it neither relaunches nor records
    /// it. Bounded to one second; quitting never waits longer for it.
    public func goodbye(_ reason: RigSupervisorGoodbyeReason) async {
        guard state.withLock({ $0.connected }) else { return }
        state.withLock { $0.expectingExit = true }
        do {
            let _: Bool = try await currentClient().call("goodbye", timeout: .seconds(1), policy: .unlimited, retryOnInterruption: false) { proxy, reply in
                proxy.goodbye(reason: reason.rawValue) { reply($0) }
            }
            Self.log.notice("goodbye sent: \(reason.rawValue, privacy: .public)")
        } catch {
            Self.log.error("goodbye failed: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: The user's toggle

    /// Registers or unregisters the agent. Returns an error message for the UI, or nil.
    public func setAutoRecoveryEnabled(_ enabled: Bool) async -> String? {
        let service = SupervisorAgent.service
        if enabled {
            do {
                try service.register()
            } catch {
                Self.log.error("register failed: \(error.localizedDescription, privacy: .public)")
                if service.status == .requiresApproval {
                    update(.off(reason: Self.needsApproval))
                    SMAppService.openSystemSettingsLoginItems()
                    return nil
                }
                return error.localizedDescription
            }
            state.withLock { $0.connected = false }
            _ = await connect()
            return nil
        }
        state.withLock { $0.expectingExit = true }
        do {
            try await service.unregister()
        } catch {
            Self.log.error("unregister failed: \(error.localizedDescription, privacy: .public)")
            state.withLock { $0.expectingExit = false }
            return error.localizedDescription
        }
        currentClient().invalidate()
        state.withLock { $0.connected = false }
        update(.off(reason: Self.turnedOff))
        return nil
    }

    // MARK: Connection

    static let turnedOff = String(localized: "Automatic recovery is off.")
    static let turnedOffInSettings = String(localized: "Automatic recovery was turned off in Login Items & Extensions.")
    static let needsApproval = String(localized: "Allow Rig in Login Items & Extensions to turn on automatic recovery.")
    static let notAnswering = String(localized: "The recovery agent did not answer.")

    private func connect() async -> RecoveryState {
        switch SupervisorAgent.status {
        case .notRegistered, .notFound:
            update(.off(reason: Self.turnedOff))
            return stateFromLedger(autoRecovery: autoRecovery)
        case .requiresApproval:
            update(.off(reason: Self.needsApproval))
            return stateFromLedger(autoRecovery: autoRecovery)
        case .enabled:
            break
        @unknown default:
            update(.off(reason: Self.turnedOff))
            return stateFromLedger(autoRecovery: autoRecovery)
        }

        for attempt in 0..<3 {
            do {
                let data: Data? = try await currentClient().call("hello", policy: .unlimited) { [pid, build] proxy, reply in
                    proxy.hello(pid: pid, build: build) { reply($0) }
                }
                guard let data, let answer = try? RigSupervisorCoding.decoder.decode(RigSupervisorHelloReply.self, from: data) else {
                    Self.log.error("unreadable hello reply")
                    break
                }
                guard answer.versionMatches else {
                    // The old supervisor replies and exits; launchd starts this bundle's binary
                    // on the next connection (§2.1, after a Sparkle update).
                    Self.log.notice("supervisor build \(answer.supervisorBuild, privacy: .public) != \(self.build, privacy: .public); reconnecting (attempt \(attempt + 1))")
                    state.withLock { $0.expectingExit = true }
                    try? await Task.sleep(for: .seconds(1))
                    currentClient().invalidate()
                    continue
                }
                state.withLock {
                    $0.connected = true
                    $0.expectingExit = false
                }
                update(.on)
                Self.log.notice("supervisor said hello: \(answer.quarantined.count) quarantined, safe mode \(answer.safeMode)")
                return recoveryState(from: answer)
            } catch {
                Self.log.error("hello failed: \(String(describing: error), privacy: .public)")
                break
            }
        }
        state.withLock { $0.expectingExit = false }
        update(.off(reason: Self.notAnswering))
        return stateFromLedger(autoRecovery: autoRecovery)
    }

    private func currentClient() -> XPCClient<any RigSupervisorProtocol> {
        client.withLock { existing in
            if let existing { return existing }
            let made = XPCClient<any RigSupervisorProtocol>(
                machServiceName: RigXPCServiceName.supervisor,
                defaultTimeout: .seconds(3),
                onConnectionReset: { [weak self] in self?.connectionReset() },
                interface: { NSXPCInterface(with: RigSupervisorProtocol.self) }
            )
            existing = made
            return made
        }
    }

    /// The supervisor went away without being asked to. Not a crash of Rig: most likely
    /// the user turned it off in Login Items, which ends it at once [VM]. If the agent is
    /// still enabled (the supervisor itself died), say hello again.
    private func connectionReset() {
        let (expected, wasConnected) = state.withLock { s -> (Bool, Bool) in
            let result = (s.expectingExit, s.connected)
            s.connected = false
            return result
        }
        guard !expected, wasConnected else { return }
        Self.log.notice("supervisor connection interrupted without a version change")
        update(.off(reason: Self.turnedOffInSettings))
        let shouldRetry = state.withLock { s -> Bool in
            guard !s.reconnecting else { return false }
            s.reconnecting = true
            return true
        }
        guard shouldRetry else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self else { return }
            defer { self.state.withLock { $0.reconnecting = false } }
            guard SupervisorAgent.status == .enabled else { return }
            _ = await self.connect()
        }
    }

    private func update(_ status: AutoRecoveryStatus) {
        let handler = state.withLock { s -> (@Sendable (AutoRecoveryStatus) -> Void)? in
            guard s.autoRecovery != status else { return nil }
            s.autoRecovery = status
            return s.onAutoRecoveryChange
        }
        handler?(status)
    }

    // MARK: State

    private func recoveryState(from answer: RigSupervisorHelloReply) -> RecoveryState {
        var quarantined: [String: CrashSummary] = [:]
        for entry in answer.quarantined {
            quarantined[entry.moduleID] = CrashSummary(
                moduleID: entry.moduleID,
                crashCount: entry.crashCount,
                lastCrashAt: entry.lastCrashAt,
                build: entry.build
            )
        }
        return RecoveryState(
            quarantined: quarantined,
            safeMode: answer.safeMode,
            lastRecovery: answer.lastRecovery.map { Self.describe(module: $0.moduleID, at: $0.exitedAt) },
            autoRecovery: autoRecovery
        )
    }

    private func stateFromLedger(autoRecovery: AutoRecoveryStatus) -> RecoveryState {
        let effective = policy.effectiveState(of: ledger(), build: build)
        var quarantined: [String: CrashSummary] = [:]
        for (module, entry) in effective.quarantined {
            quarantined[module] = CrashSummary(moduleID: module, crashCount: entry.crashCount, lastCrashAt: entry.lastCrashAt, build: entry.build)
        }
        return RecoveryState(
            quarantined: quarantined,
            safeMode: effective.safeMode != nil,
            lastRecovery: effective.lastRecovery.map { Self.describe(module: $0.module, at: $0.exitedAt) },
            autoRecovery: autoRecovery
        )
    }

    private static func describe(module: String, at date: Date) -> String {
        let when = date.formatted(date: .abbreviated, time: .shortened)
        switch module {
        case CrashCulprit.core, CrashCulprit.unknown:
            return "Rig quit unexpectedly (\(when)) and was reopened."
        default:
            return "Rig quit unexpectedly in \(module) (\(when)) and was reopened."
        }
    }
}
