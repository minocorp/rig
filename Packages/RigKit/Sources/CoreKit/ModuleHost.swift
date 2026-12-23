import AppKit
import Foundation
import Observation
import ServiceManagement

/// Pauses the InputRouter and Carbon hotkeys, for recording a shortcut (K6). It ends when
/// `end()` is called, when `window` closes, or after the timeout, whichever comes first.
@MainActor
public final class InputSuspension {
    private var onEnd: (() -> Void)?
    private var observer: NSObjectProtocol?
    private var timeoutTask: Task<Void, Never>?

    init(window: NSWindow?, timeout: Duration, onEnd: @escaping () -> Void) {
        self.onEnd = onEnd
        if let window {
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                // rig-allow: assume-isolated observer registered with queue: .main
                MainActor.assumeIsolated { self?.end() }
            }
        }
        timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            self?.end()
        }
    }

    public var isActive: Bool { onEnd != nil }

    public func end() {
        guard let onEnd else { return }
        self.onEnd = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
        onEnd()
    }
}

/// Runs the modules (§3.3): one serialized reconcile per module, start and stop timeouts,
/// automatic retries, recovery state from the supervisor, and the boot order that
/// reconciles persistent effects before any module starts.
@MainActor
@Observable
public final class ModuleHost {
    /// Start and stop limits and the retry schedule (§3.3). Tests shorten them.
    public struct Timing: Sendable {
        public var start: Duration = .seconds(10)
        public var stop: Duration = .seconds(10)
        public var quit: Duration = .seconds(5)
        public var retryDelays: [TimeInterval] = [5, 30, 300]

        public static let standard = Timing()
    }

    public let timing: Timing

    public let configStore: ConfigStore
    public let permissionCenter: PermissionCenter
    public let carbonEngine: CarbonHotkeyEngine
    public let hotkeyRegistry: HotkeyRegistry
    public let helperManager: PrivilegedHelperManager
    public let inputRouter: InputRouter
    public let systemEffects: SystemEffects
    public let context: ModuleSettingsContext

    public private(set) var modules: [any UtilityModule] = []
    public private(set) var states: [String: ModuleState] = [:]
    public private(set) var laneStates: [InputLane: LaneState] = [:]
    public private(set) var recoveryState: RecoveryState = .none
    public private(set) var launchAtLoginError: String?
    public private(set) var lastHang: HangEvent?
    public private(set) var isInputSuspended = false

    @ObservationIgnored private let recovery: any RecoveryStateProvider
    @ObservationIgnored private var slots: [String: ModuleSlot] = [:]
    @ObservationIgnored private var axClients: [String: AXClient] = [:]
    @ObservationIgnored private let sleepMonitor: SleepMonitor
    @ObservationIgnored private var suspensions: Set<ObjectIdentifier> = []
    @ObservationIgnored private var watchdog: MainThreadWatchdog?
    @ObservationIgnored private var hasBooted = false
    @ObservationIgnored private var isShuttingDown = false

    @MainActor
    private final class ModuleSlot {
        var runtime: ModuleRuntime?
        var generation: UInt64 = 0
        var isReconciling = false
        var pending = false
        var userRequested = false
        var retryDue = false
        var retryAttempt = 0
        var retryTask: Task<Void, Never>?
        var lastMissing: Set<SystemPermission> = []

        func cancelRetry() {
            retryTask?.cancel()
            retryTask = nil
            retryDue = false
        }
    }

    public convenience init(
        modules: [any UtilityModule],
        recovery: any RecoveryStateProvider = NoRecoveryStateProvider(),
        systemEffects: SystemEffects = SystemEffects(),
        inputRouter: InputRouter = InputRouter()
    ) {
        self.init(
            modules: modules,
            configStore: ConfigStore(),
            recovery: recovery,
            systemEffects: systemEffects,
            inputRouter: inputRouter,
            timing: .standard,
            sleepMonitor: .shared
        )
    }

    init(
        modules: [any UtilityModule],
        configStore: ConfigStore,
        recovery: any RecoveryStateProvider,
        systemEffects: SystemEffects,
        inputRouter: InputRouter,
        timing: Timing,
        sleepMonitor: SleepMonitor
    ) {
        let permissionCenter = PermissionCenter()
        let carbonEngine = CarbonHotkeyEngine()
        let hotkeyRegistry = HotkeyRegistry(configStore: configStore, carbonEngine: carbonEngine)
        let helperManager = PrivilegedHelperManager()
        self.configStore = configStore
        self.permissionCenter = permissionCenter
        self.carbonEngine = carbonEngine
        self.hotkeyRegistry = hotkeyRegistry
        self.helperManager = helperManager
        self.inputRouter = inputRouter
        self.systemEffects = systemEffects
        self.recovery = recovery
        self.timing = timing
        self.sleepMonitor = sleepMonitor
        self.context = ModuleSettingsContext(
            configStore: configStore,
            permissionCenter: permissionCenter,
            hotkeyRegistry: hotkeyRegistry,
            helperManager: helperManager
        )
        self.modules = modules
        context.host = self

        for module in modules {
            states[module.id] = .off
            slots[module.id] = ModuleSlot()
            axClients[module.id] = AXClient(moduleID: module.id)
            configStore.registerDefaultHotkeys(module.defaultHotkeys)
            hotkeyRegistry.registerDescriptors(module.hotkeyDescriptors)
        }
        laneStates = inputRouter.laneStates

        permissionCenter.onAccessibilityRevoked = { [weak self] in
            self?.permissionsChanged()
        }
        permissionCenter.onPermissionsChanged = { [weak self] in
            self?.permissionsChanged()
        }
        configStore.onConfigChanged = { [weak self] changedModuleID in
            Task { @MainActor [weak self] in
                await self?.configChanged(changedModuleID)
            }
        }
        inputRouter.setEventHandler { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleRouterEvent(event)
            }
        }
    }

    // MARK: Boot and quit

    /// The launch order (§2, §5.2): config, recovery state, effect reconcile, then modules.
    public func boot() async {
        guard !hasBooted else { return }
        hasBooted = true
        await configStore.load()
        await Self.removeLegacySentinels([
            configStore.configFileURL.deletingLastPathComponent(),
            ConfigStore.defaultConfigDirectory(),
        ])
        recoveryState = await recovery.loadRecoveryState()
        if case .off(let reason) = recoveryState.autoRecovery {
            RigLog.host.info("automatic recovery is off: \(reason, privacy: .public)")
        }

        permissionCenter.refresh()
        helperManager.refreshStatus()
        await migrateLegacyEffects()
        let starting = Set(modules.map(\.id).filter { willStart($0) })
        let reports = await systemEffects.reconcileAtBoot { starting.contains($0) }
        for report in reports where !report.succeeded {
            RigLog.effects.error("could not undo \(report.effect.description, privacy: .public) left by \(report.owner, privacy: .public)")
        }

        KeyboardLayoutCache.shared.startObserving()
        permissionCenter.startMonitoring()
        updateInputPermission()
        startWatchdog()
        await reconcileAll()
    }

    /// Quitting (§3.3): every module stops in parallel within 5 s in total; past that,
    /// runtimes are closed without waiting and persistent effects are undone directly, so
    /// quitting (and Sparkle's relaunch) is never blocked by one module (K8).
    public func shutdown() async {
        guard !isShuttingDown else { return }
        isShuttingDown = true
        permissionCenter.stopMonitoring()
        for slot in slots.values {
            slot.cancelRetry()
        }
        let running = modules.filter { slots[$0.id]?.runtime != nil }
        do {
            try await withTimeout(timing.quit) { [weak self] in
                await withTaskGroup(of: Void.self) { group in
                    for module in running {
                        group.addTask { await self?.stopForQuit(module) }
                    }
                }
            }
        } catch {
            RigLog.host.error("modules did not stop within \(self.timing.quit); quitting anyway")
        }
        for (id, slot) in slots {
            if let runtime = slot.runtime {
                RigLog.host.error("\(id, privacy: .public) still running at quit; closing its runtime")
                slot.runtime = nil
                runtime.closeResources()
            }
        }
        inputRouter.shutdown()
        carbonEngine.shutdown()
        await systemEffects.releaseEverything()
        watchdog?.stop()
        helperManager.invalidateConnection()
        await configStore.flush()
    }

    private func stopForQuit(_ module: any UtilityModule) async {
        guard let slot = slots[module.id] else { return }
        _ = await stop(module, slot)
        states[module.id] = .off
    }

    @concurrent
    private nonisolated static func removeLegacySentinels(_ directories: [URL]) async {
        for directory in Set(directories) {
            let sentinels = RigPaths.standard.legacySentinels(in: directory)
            if FileManager.default.fileExists(atPath: sentinels.path) {
                try? FileManager.default.removeItem(at: sentinels)
            }
        }
    }

    /// Rig 2.2 kept effect state in UserDefaults (§13).
    private func migrateLegacyEffects() async {
        let defaults = UserDefaults.standard
        let hyperKey = "rig.input.hyperkeyHIDActive"
        let scalingKey = "rig.input.savedOriginalMouseScaling"
        guard defaults.object(forKey: hyperKey) != nil || defaults.object(forKey: scalingKey) != nil else { return }
        let hyperFlag = defaults.bool(forKey: hyperKey)
        let scaling = defaults.object(forKey: scalingKey) as? Double
        await systemEffects.migrateLegacy(hyperkeyFlagWasSet: hyperFlag, savedMouseScaling: scaling, owner: RigModuleID.input)
        defaults.removeObject(forKey: hyperKey)
        defaults.removeObject(forKey: scalingKey)
    }

    private func startWatchdog() {
        let log = DiagnosticsLog(url: RigPaths.standard.hangLog)
        let watchdog = MainThreadWatchdog { [weak self] event in
            log.append(event)
            Task { @MainActor [weak self] in self?.lastHang = event }
        }
        watchdog.start()
        self.watchdog = watchdog
    }

    // MARK: Queries

    public func module(id: String) -> (any UtilityModule)? {
        modules.first { $0.id == id }
    }

    public func state(for id: String) -> ModuleState {
        states[id] ?? .off
    }

    /// The running runtime of a module, if any.
    public func runtime(for id: String) -> ModuleRuntime? {
        slots[id]?.runtime
    }

    /// Lanes that are not running although handlers want them, for a Settings warning.
    public var troubledLanes: [(InputLane, LaneState)] {
        InputLane.allCases.compactMap { lane in
            switch laneStates[lane] {
            case .blocked, .recovering:
                return (lane, laneStates[lane] ?? .off)
            default:
                return nil
            }
        }
    }

    // MARK: User actions

    public func setModuleEnabled(_ id: String, enabled: Bool) async {
        configStore.setModuleEnabled(id, enabled: enabled)
        slots[id]?.retryAttempt = 0
        await reconcile(id, userRequested: true)
    }

    /// Try Again after a failure: starts now and restarts the retry schedule.
    public func retry(moduleID: String) async {
        slots[moduleID]?.retryAttempt = 0
        await reconcile(moduleID, userRequested: true)
    }

    public func clearQuarantine(moduleID: String) async {
        await recovery.clearQuarantine(moduleID: moduleID)
        recoveryState = await recovery.loadRecoveryState()
        recoveryState.quarantined[moduleID] = nil
        await reconcile(moduleID, userRequested: true)
    }

    public func exitSafeMode() async {
        await recovery.exitSafeMode()
        recoveryState = await recovery.loadRecoveryState()
        recoveryState.safeMode = false
        await reconcileAll()
    }

    /// Login launch is the supervisor's job (§2.1, §13): the toggle writes
    /// `runtime/supervisor-policy.json` and, when turned on, registers the agent.
    public func setLaunchAtLogin(_ enabled: Bool) {
        configStore.setLaunchAtLogin(enabled)
        do {
            try SupervisorAgent.setLaunchAtLogin(enabled)
            launchAtLoginError = nil
        } catch {
            RigLog.host.error("launch at login: \(error.localizedDescription, privacy: .public)")
            launchAtLoginError = error.localizedDescription
        }
    }

    /// Pauses input handling while the user records a shortcut (K6).
    public func suspendInput(reason: String, window: NSWindow? = nil, timeout: Duration = .seconds(30)) -> InputSuspension {
        var key: ObjectIdentifier?
        let suspension = InputSuspension(window: window, timeout: timeout) { [weak self] in
            guard let self, let key else { return }
            self.suspensions.remove(key)
            self.applySuspension()
        }
        key = ObjectIdentifier(suspension)
        suspensions.insert(ObjectIdentifier(suspension))
        RigLog.host.info("input suspended: \(reason, privacy: .public)")
        applySuspension()
        return suspension
    }

    private func applySuspension() {
        let suspended = !suspensions.isEmpty
        guard suspended != isInputSuspended else { return }
        isInputSuspended = suspended
        inputRouter.setSuspended(suspended)
        if suspended {
            hotkeyRegistry.suspendForRecording()
        } else {
            hotkeyRegistry.resumeAfterRecording()
        }
    }

    // MARK: Reconcile

    public func reconcileAll() async {
        let ids = modules.map(\.id)
        await withTaskGroup(of: Void.self) { group in
            for id in ids {
                group.addTask { [weak self] in await self?.reconcile(id, userRequested: false) }
            }
        }
    }

    public func reconcile(moduleID: String) async {
        await reconcile(moduleID, userRequested: false)
    }

    /// Serialized per module: a reconcile that arrives while one runs is folded into one
    /// more pass. Different modules never wait for each other (K8).
    private func reconcile(_ id: String, userRequested: Bool) async {
        guard let slot = slots[id], let module = module(id: id), !isShuttingDown else { return }
        if userRequested {
            slot.userRequested = true
        }
        if slot.isReconciling {
            slot.pending = true
            return
        }
        slot.isReconciling = true
        defer { slot.isReconciling = false }
        repeat {
            slot.pending = false
            let force = slot.userRequested || slot.retryDue
            slot.userRequested = false
            slot.retryDue = false
            await reconcileOnce(module, slot, force: force)
        } while slot.pending && !isShuttingDown
    }

    private func willStart(_ id: String) -> Bool {
        guard let module = module(id: id), configStore.isModuleEnabled(id) else { return false }
        if recoveryState.safeMode || recoveryState.quarantined[id] != nil { return false }
        return permissionCenter.missingPermissions(for: module.requiredPermissions).isEmpty
    }

    private func reconcileOnce(_ module: any UtilityModule, _ slot: ModuleSlot, force: Bool) async {
        let id = module.id
        let enabled = configStore.isModuleEnabled(id)
        let missing = permissionCenter.missingPermissions(for: module.requiredPermissions)
        slot.lastMissing = missing

        let target: ModuleState?
        if !enabled {
            target = .off
        } else if let summary = recoveryState.quarantined[id] {
            target = .quarantined(summary)
        } else if recoveryState.safeMode {
            target = .safeMode
        } else if !missing.isEmpty {
            target = .needsPermission(missing)
        } else {
            target = nil
        }

        if let target {
            slot.cancelRetry()
            if !enabled {
                slot.retryAttempt = 0
            }
            let stopped = slot.runtime == nil ? true : await stop(module, slot)
            states[id] = stopped ? target : .failed(reason: .stopTimeout, nextRetry: nil)
            await systemEffects.finishClaims(owner: id)
            return
        }

        if slot.runtime != nil { return }
        if case .failed = states[id], !force { return }
        await start(module, slot)
    }

    private func makeRuntime(for module: any UtilityModule, generation: UInt64) -> ModuleRuntime {
        let descriptor = module.descriptor
        let ax = axClients[descriptor.id] ?? AXClient(moduleID: descriptor.id)
        return ModuleRuntime(
            descriptor: descriptor,
            generation: generation,
            configStore: configStore,
            settingsContext: context,
            router: inputRouter,
            hotkeyRegistry: hotkeyRegistry,
            effects: systemEffects,
            ax: ax,
            helper: helperManager,
            sleepMonitor: sleepMonitor
        )
    }

    private func start(_ module: any UtilityModule, _ slot: ModuleSlot) async {
        let id = module.id
        slot.cancelRetry()
        slot.generation += 1
        let runtime = makeRuntime(for: module, generation: slot.generation)
        slot.runtime = runtime
        states[id] = .starting
        runtime.onHealthChange = { [weak self, weak slot, weak runtime] health in
            guard let self, let slot, let runtime, slot.runtime === runtime else { return }
            if case .running = self.states[id] {
                self.states[id] = .running(health)
            }
        }

        let failure: ModuleFailureReason?
        do {
            try await withTimeout(timing.start) {
                try await module.start(runtime)
            }
            failure = nil
        } catch is TimeoutError {
            failure = .startTimeout
        } catch {
            failure = .threw(String(describing: error))
            // Modules not yet ported clean up raw resources in willStop.
            _ = try? await withTimeout(timing.stop) {
                await module.willStop(runtime)
            }
        }

        if let failure {
            RigLog.host.error("\(id, privacy: .public) failed to start: \(failure.description, privacy: .public)")
            if slot.runtime === runtime {
                slot.runtime = nil
            }
            await runtime.close()
            states[id] = .failed(reason: failure, nextRetry: scheduleRetry(id, slot))
        } else if slot.runtime === runtime {
            slot.retryAttempt = 0
            states[id] = .running(runtime.health)
            RigLog.host.info("\(id, privacy: .public) running (generation \(runtime.generation))")
        }
        await systemEffects.finishClaims(owner: id)
    }

    /// Returns false when `willStop` ran past the stop timeout. The runtime is closed either way.
    private func stop(_ module: any UtilityModule, _ slot: ModuleSlot) async -> Bool {
        guard let runtime = slot.runtime else { return true }
        var finished = true
        do {
            try await withTimeout(timing.stop) {
                await module.willStop(runtime)
            }
        } catch {
            finished = false
            RigLog.host.error("\(module.id, privacy: .public) did not stop within \(self.timing.stop)")
        }
        if slot.runtime === runtime {
            slot.runtime = nil
        }
        await runtime.close()
        return finished
    }

    private func scheduleRetry(_ id: String, _ slot: ModuleSlot) -> Date? {
        guard slot.retryAttempt < timing.retryDelays.count else { return nil }
        let delay = timing.retryDelays[slot.retryAttempt]
        slot.retryAttempt += 1
        slot.retryTask?.cancel()
        slot.retryTask = Task { @MainActor [weak self, weak slot] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, let slot else { return }
            slot.retryTask = nil
            slot.retryDue = true
            await self.reconcile(id, userRequested: false)
        }
        return Date().addingTimeInterval(delay)
    }

    // MARK: Events

    private func configChanged(_ moduleID: String?) async {
        guard hasBooted, !isShuttingDown else { return }
        if let moduleID {
            if configStore.isModuleEnabled(moduleID), let runtime = slots[moduleID]?.runtime, let module = module(id: moduleID) {
                await module.configDidChange(runtime)
            }
            await reconcile(moduleID, userRequested: false)
            return
        }
        // A reload, an import or a new folder: anything may have changed (K10).
        hotkeyRegistry.rebindAllActive()
        await reconcileAll()
        for module in modules {
            if let runtime = slots[module.id]?.runtime {
                await module.configDidChange(runtime)
            }
        }
    }

    /// Restarts only modules whose missing required permissions changed. Event taps
    /// recover on their own in the InputRouter (§4, K2).
    private func permissionsChanged() {
        guard hasBooted, !isShuttingDown else { return }
        helperManager.refreshStatus()
        updateInputPermission()
        for module in modules {
            guard let slot = slots[module.id] else { continue }
            let missing = permissionCenter.missingPermissions(for: module.requiredPermissions)
            if missing != slot.lastMissing {
                let id = module.id
                Task { @MainActor [weak self] in await self?.reconcile(id, userRequested: false) }
            }
        }
    }

    private func updateInputPermission() {
        let granted = permissionCenter.accessibilityGranted || permissionCenter.accessibilityLimitedToSomeApps
        inputRouter.setPermission(granted: granted)
    }

    private func handleRouterEvent(_ event: InputRouterEvent) {
        switch event {
        case .laneStateChanged(let lane, let state):
            laneStates[lane] = state
        case .handlerSuspended(let moduleID, let label, _, _):
            slots[moduleID]?.runtime?.degrade("Paused for a moment because it responded too slowly to a key or the mouse. It resumes on its own.", key: "input.\(label)")
        case .handlerResumed(let moduleID, let label):
            slots[moduleID]?.runtime?.recover(key: "input.\(label)")
        }
    }
}
