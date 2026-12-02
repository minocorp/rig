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
    public let inputTap: DedicatedInputTap
    public let scopedTap: ScopedEventTap
    public let circuitBreaker: CircuitBreaker
    public private(set) var context: ModuleContext!

    public private(set) var modules: [any UtilityModule] = []
    public private(set) var states: [String: ModuleState] = [:]

    public init(modules: [any UtilityModule]) {
        self.configStore = ConfigStore()
        self.permissionCenter = PermissionCenter()
        self.carbonEngine = CarbonHotkeyEngine()
        self.hotkeyRegistry = HotkeyRegistry(configStore: configStore, carbonEngine: carbonEngine)
        self.inputTap = DedicatedInputTap()
        self.scopedTap = ScopedEventTap()
        self.circuitBreaker = CircuitBreaker()
        self.modules = modules
        self.context = ModuleContext(
            configStore: configStore,
            permissionCenter: permissionCenter,
            hotkeyRegistry: hotkeyRegistry,
            inputTap: inputTap,
            scopedTap: scopedTap,
            host: self
        )

        for mod in modules {
            states[mod.id] = .stopped
        }

        permissionCenter.onAccessibilityRevoked = { [weak self] in
            self?.handleAccessibilityRevoked()
        }
        permissionCenter.onPermissionsChanged = { [weak self] in
            Task { @MainActor [weak self] in
                await self?.reconcileAll()
            }
        }
        configStore.onConfigChanged = { [weak self] in
            Task { @MainActor [weak self] in
                await self?.notifyConfigReload()
            }
        }
    }

    public func boot() async {
        permissionCenter.refresh()
        permissionCenter.startMonitoring()
        await reconcileAll()
    }

    public func shutdown() async {
        permissionCenter.stopMonitoring()
        inputTap.stop()
        scopedTap.stopAll()
        carbonEngine.unregisterAll()
        for mod in modules where states[mod.id]?.isRunning == true {
            await mod.stop()
            states[mod.id] = .stopped
        }
    }

    public func module(id: String) -> (any UtilityModule)? {
        modules.first { $0.id == id }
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

    public func reconcileAll() async {
        for mod in modules {
            await reconcile(moduleID: mod.id)
        }
    }

    public func reconcile(moduleID: String) async {
        guard let mod = module(id: moduleID) else { return }
        let enabled = configStore.isModuleEnabled(moduleID)
        let currentState = states[moduleID] ?? .stopped

        if !enabled {
            if currentState.isRunning {
                await mod.stop()
            }
            hotkeyRegistry.unbindAllForModule(moduleID)
            states[moduleID] = .stopped
            return
        }

        if circuitBreaker.isTripped(moduleID: moduleID) {
            states[moduleID] = .circuitOpen("Disabled after repeated launch crashes")
            return
        }

        let missing = permissionCenter.missingPermissions(for: mod.requiredPermissions)
        if !missing.isEmpty {
            if currentState.isRunning {
                await mod.stop()
            }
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
            let cb = circuitBreaker
            Task {
                try? await Task.sleep(for: .seconds(5))
                cb.markStable(moduleID: moduleID)
            }
        } catch {
            circuitBreaker.markStable(moduleID: moduleID)
            states[moduleID] = .error(error.localizedDescription)
        }
    }

    private func handleAccessibilityRevoked() {
        // Immediately invalidate active CGEventTaps to prevent macOS input freezes.
        inputTap.stop()
        scopedTap.stopAll()
        Task { @MainActor [weak self] in
            await self?.reconcileAll()
        }
    }

    private func notifyConfigReload() async {
        for mod in modules where states[mod.id]?.isRunning == true {
            await mod.reloadConfig(context: context)
        }
    }
}
