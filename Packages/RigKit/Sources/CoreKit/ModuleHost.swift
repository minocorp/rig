import Foundation
import Observation
import ServiceManagement

@MainActor
@Observable
public final class ModuleHost {
    public let configStore: ConfigStore
    public let permissionCenter: PermissionCenter
    public let carbonEngine: CarbonHotkeyEngine
    public let hotkeyRegistry: HotkeyRegistry
    public let eventTap: EventTapEngine
    public let helperManager: PrivilegedHelperManager
    public let circuitBreaker: CircuitBreaker
    public private(set) var context: ModuleContext!

    public private(set) var modules: [any UtilityModule] = []
    public private(set) var states: [String: ModuleState] = [:]
    public private(set) var lastTapWarning: String?

    private var stabilityTasks: [String: Task<Void, Never>] = [:]
    private var activeReconciles: Set<String> = []
    private var pendingReconciles: Set<String> = []

    public init(modules: [any UtilityModule]) {
        self.configStore = ConfigStore()
        self.permissionCenter = PermissionCenter()
        self.carbonEngine = CarbonHotkeyEngine()
        self.hotkeyRegistry = HotkeyRegistry(configStore: configStore, carbonEngine: carbonEngine)
        self.eventTap = EventTapEngine()
        self.helperManager = PrivilegedHelperManager()
        self.circuitBreaker = CircuitBreaker(baseDirectory: configStore.configFileURL.deletingLastPathComponent())
        self.modules = modules
        self.context = ModuleContext(
            configStore: configStore,
            permissionCenter: permissionCenter,
            hotkeyRegistry: hotkeyRegistry,
            eventTap: eventTap,
            helperManager: helperManager,
            host: self
        )

        // Register all module metadata, default hotkeys, and descriptors up front
        for mod in modules {
            states[mod.id] = .stopped
            configStore.registerDefaultHotkeys(mod.defaultHotkeys)
            hotkeyRegistry.registerDescriptors(mod.hotkeyDescriptors)
        }

        permissionCenter.onAccessibilityRevoked = { [weak self] in
            self?.handleAccessibilityRevoked()
        }
        permissionCenter.onPermissionsChanged = { [weak self] in
            Task { @MainActor [weak self] in
                self?.helperManager.refreshStatus()
                await self?.reconcileAll()
            }
        }
        configStore.onConfigChanged = { [weak self] changedModuleID in
            Task { @MainActor [weak self] in
                await self?.notifyConfigReload(changedModuleID: changedModuleID)
            }
        }
        eventTap.onTapFailure = { [weak self] message in
            Task { @MainActor [weak self] in
                self?.lastTapWarning = message
                self?.permissionCenter.refresh()
            }
        }
    }

    public func boot() async {
        permissionCenter.refresh()
        helperManager.refreshStatus()
        permissionCenter.startMonitoring()
        await reconcileAll()
    }

    public func shutdown() async {
        permissionCenter.stopMonitoring()
        for task in stabilityTasks.values {
            task.cancel()
        }
        stabilityTasks.removeAll()

        eventTap.stopAll()
        carbonEngine.shutdown()
        for mod in modules where states[mod.id]?.isRunning == true {
            await mod.stop()
            states[mod.id] = .stopped
        }
        helperManager.invalidateConnection()
        configStore.flushNow()
    }

    public func module(id: String) -> (any UtilityModule)? {
        modules.first { $0.id == id }
    }

    public func modules(in category: ModuleCategory) -> [any UtilityModule] {
        modules.filter { $0.category == category }
    }

    public func state(for id: String) -> ModuleState {
        states[id] ?? .stopped
    }

    public func setModuleEnabled(_ id: String, enabled: Bool) async {
        configStore.setModuleEnabled(id, enabled: enabled)
        if enabled {
            circuitBreaker.reset(moduleID: id)
        }
        await reconcile(moduleID: id)
    }

    public func resetCircuitBreaker(moduleID: String) async {
        circuitBreaker.reset(moduleID: moduleID)
        await reconcile(moduleID: moduleID)
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        configStore.setLaunchAtLogin(enabled)
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // Best-effort outside notarized /Applications install
        }
    }

    public func suspendHotkeysForRecording(_ suspended: Bool) {
        eventTap.setSuspended(suspended)
        if suspended {
            hotkeyRegistry.suspendForRecording()
        } else {
            hotkeyRegistry.resumeAfterRecording()
        }
    }

    public func reconcileAll() async {
        for mod in modules {
            await reconcile(moduleID: mod.id)
        }
    }

    public func reconcile(moduleID: String) async {
        if activeReconciles.contains(moduleID) {
            pendingReconciles.insert(moduleID)
            return
        }
        activeReconciles.insert(moduleID)
        defer {
            activeReconciles.remove(moduleID)
            if pendingReconciles.remove(moduleID) != nil {
                Task { @MainActor [weak self] in
                    await self?.reconcile(moduleID: moduleID)
                }
            }
        }

        guard let mod = module(id: moduleID) else { return }
        let enabled = configStore.isModuleEnabled(moduleID)
        let currentState = states[moduleID] ?? .stopped

        if !enabled {
            stabilityTasks.removeValue(forKey: moduleID)?.cancel()
            if currentState.isRunning {
                await mod.stop()
            }
            hotkeyRegistry.unbindAllForModule(moduleID)
            eventTap.removeHandlers(prefix: "\(moduleID).")
            states[moduleID] = .stopped
            return
        }

        if circuitBreaker.isTripped(moduleID: moduleID) {
            states[moduleID] = .circuitOpen("Disabled after repeated launch crashes")
            return
        }

        let missing = permissionCenter.missingPermissions(for: mod.requiredPermissions)
        if !missing.isEmpty {
            stabilityTasks.removeValue(forKey: moduleID)?.cancel()
            if currentState.isRunning {
                await mod.stop()
            }
            hotkeyRegistry.unbindAllForModule(moduleID)
            eventTap.removeHandlers(prefix: "\(moduleID).")
            states[moduleID] = .needsPermission(missing)
            return
        }

        if currentState.isRunning {
            return
        }

        circuitBreaker.recordStartAttempt(moduleID: moduleID)
        do {
            try await mod.start(context: context)
            states[moduleID] = .running
            lastTapWarning = nil
            stabilityTasks[moduleID]?.cancel()
            let cb = circuitBreaker
            stabilityTasks[moduleID] = Task {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                cb.markStable(moduleID: moduleID)
            }
        } catch {
            circuitBreaker.markStable(moduleID: moduleID)
            hotkeyRegistry.unbindAllForModule(moduleID)
            eventTap.removeHandlers(prefix: "\(moduleID).")
            states[moduleID] = .error(error.localizedDescription)
        }
    }

    private func handleAccessibilityRevoked() {
        eventTap.stopAll()
        Task { @MainActor [weak self] in
            await self?.reconcileAll()
        }
    }

    private func notifyConfigReload(changedModuleID: String?) async {
        if let targetID = changedModuleID {
            if states[targetID]?.isRunning == true, let mod = module(id: targetID) {
                await mod.reloadConfig(context: context)
            }
            return
        }
        hotkeyRegistry.rebindAllActive()
        for mod in modules where states[mod.id]?.isRunning == true {
            await mod.reloadConfig(context: context)
        }
    }
}
