import Foundation
import Observation

public struct HotkeyDescriptor: Identifiable, Sendable {
    public let id: String
    public let moduleID: String
    public let moduleName: String
    public let actionTitle: String
    public let usesCarbonEngine: Bool

    public init(
        id: String,
        moduleID: String,
        moduleName: String,
        actionTitle: String,
        usesCarbonEngine: Bool = true
    ) {
        self.id = id
        self.moduleID = moduleID
        self.moduleName = moduleName
        self.actionTitle = actionTitle
        self.usesCarbonEngine = usesCarbonEngine
    }
}

@MainActor
@Observable
public final class HotkeyRegistry {
    public private(set) var descriptors: [HotkeyDescriptor] = []
    public private(set) var systemHotkeys: [SystemHotkeyConflict] = []

    private let configStore: ConfigStore
    private let carbonEngine: CarbonHotkeyEngine
    private var carbonIDs: [String: UInt32] = [:]
    private var actionHandlers: [String: @MainActor () -> Void] = [:]

    public init(configStore: ConfigStore, carbonEngine: CarbonHotkeyEngine) {
        self.configStore = configStore
        self.carbonEngine = carbonEngine
        self.systemHotkeys = SystemHotkeyReader.loadActiveSystemHotkeys()
    }

    public func refreshSystemHotkeys() {
        systemHotkeys = SystemHotkeyReader.loadActiveSystemHotkeys()
    }

    public func registerDescriptor(_ descriptor: HotkeyDescriptor) {
        if !descriptors.contains(where: { $0.id == descriptor.id }) {
            descriptors.append(descriptor)
        }
    }

    public func bindCarbonAction(id: String, handler: @escaping @MainActor () -> Void) {
        actionHandlers[id] = handler
        rebindCarbon(id: id)
    }

    public func unbindCarbonAction(id: String) {
        if let cid = carbonIDs.removeValue(forKey: id) {
            carbonEngine.unregister(id: cid)
        }
        actionHandlers.removeValue(forKey: id)
    }

    public func unbindAllForModule(_ moduleID: String) {
        for desc in descriptors where desc.moduleID == moduleID {
            unbindCarbonAction(id: desc.id)
        }
    }

    public func updateShortcut(_ spec: HotkeySpec?, for actionID: String) {
        configStore.setHotkey(spec, for: actionID)
        if actionHandlers[actionID] != nil {
            rebindCarbon(id: actionID)
        }
    }

    public func rebindAllActive() {
        for id in actionHandlers.keys {
            rebindCarbon(id: id)
        }
    }

    private func rebindCarbon(id: String) {
        if let existing = carbonIDs.removeValue(forKey: id) {
            carbonEngine.unregister(id: existing)
        }
        guard let handler = actionHandlers[id],
              let spec = configStore.hotkey(for: id) else {
            return
        }
        if let cid = carbonEngine.register(spec: spec, handler: handler) {
            carbonIDs[id] = cid
        }
    }

    public func conflictDescription(for actionID: String) -> String? {
        guard let spec = configStore.hotkey(for: actionID) else { return nil }

        for other in descriptors where other.id != actionID {
            if configStore.isModuleEnabled(other.moduleID),
               configStore.hotkey(for: other.id) == spec {
                return "Conflicts with \(other.moduleName) (\(other.actionTitle))"
            }
        }

        if let sys = systemHotkeys.first(where: { $0.spec == spec }) {
            return "Used by \(sys.systemName)"
        }

        return nil
    }
}
