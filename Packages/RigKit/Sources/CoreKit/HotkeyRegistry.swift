import CoreGraphics
import Foundation
import Observation

public struct HotkeyDescriptor: Identifiable, Sendable, Equatable {
    public let id: String
    public let moduleID: String
    public let moduleName: String
    public let actionTitle: String
    public let usesCarbonEngine: Bool
    /// For window layouts: the part of the screen the action fills, in unit coordinates
    /// from the top left. Settings draws it next to the title.
    public let region: CGRect?

    public init(
        id: String,
        moduleID: String,
        moduleName: String,
        actionTitle: LocalizedStringResource,
        usesCarbonEngine: Bool = true,
        region: CGRect? = nil
    ) {
        self.id = id
        self.moduleID = moduleID
        self.moduleName = moduleName
        self.actionTitle = String(localized: actionTitle)
        self.usesCarbonEngine = usesCarbonEngine
        self.region = region
    }
}

public struct HotkeyConflictReport: Identifiable, Sendable, Equatable {
    public var id: String { actionID }
    public let actionID: String
    public let moduleName: String
    public let actionTitle: String
    public let spec: HotkeySpec
    public let reason: String
}

@MainActor
@Observable
public final class HotkeyRegistry {
    public private(set) var descriptors: [HotkeyDescriptor] = []
    public private(set) var systemHotkeys: [SystemHotkeyConflict] = []
    public private(set) var isSuspended: Bool = false
    /// Actions whose Carbon registration was refused, usually because another app owns the
    /// shortcut (K13). Settings shows these as conflicts.
    public private(set) var registrationFailures: Set<String> = []

    private let configStore: ConfigStore
    private let carbonEngine: CarbonHotkeyEngine
    private var carbonIDs: [String: UInt32] = [:]
    private var actionHandlers: [String: @MainActor () -> Void] = [:]
    private var tapShortcutObservers: [String: (HotkeySpec?) -> Void] = [:]

    public init(configStore: ConfigStore, carbonEngine: CarbonHotkeyEngine) {
        self.configStore = configStore
        self.carbonEngine = carbonEngine
        self.systemHotkeys = SystemHotkeyReader.loadActiveSystemHotkeys()
    }

    public func refreshSystemHotkeys() {
        systemHotkeys = SystemHotkeyReader.loadActiveSystemHotkeys()
    }

    public func registerDescriptor(_ descriptor: HotkeyDescriptor) {
        if let idx = descriptors.firstIndex(where: { $0.id == descriptor.id }) {
            descriptors[idx] = descriptor
        } else {
            descriptors.append(descriptor)
        }
    }

    public func registerDescriptors(_ list: [HotkeyDescriptor]) {
        for d in list {
            registerDescriptor(d)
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
        registrationFailures.remove(id)
    }

    /// Whether the action can run without its shortcut: its module is running and it does
    /// not depend on keys being held, like the window switcher.
    public func canPerform(_ actionID: String) -> Bool {
        actionHandlers[actionID] != nil
    }

    public func perform(_ actionID: String) {
        actionHandlers[actionID]?()
    }

    /// Whether the shortcut for `actionID` failed to register.
    public func registrationFailed(for actionID: String) -> Bool {
        registrationFailures.contains(actionID)
    }

    public func observeTapShortcut(id: String, onChange: @escaping (HotkeySpec?) -> Void) {
        tapShortcutObservers[id] = onChange
        onChange(configStore.hotkey(for: id))
    }

    public func removeTapShortcutObserver(id: String) {
        tapShortcutObservers.removeValue(forKey: id)
    }

    public func unbindAllForModule(_ moduleID: String) {
        for desc in descriptors where desc.moduleID == moduleID {
            unbindCarbonAction(id: desc.id)
            tapShortcutObservers.removeValue(forKey: desc.id)
        }
    }

    public func updateShortcut(_ spec: HotkeySpec?, for actionID: String) {
        configStore.setHotkey(spec, for: actionID)
        if actionHandlers[actionID] != nil {
            rebindCarbon(id: actionID)
        }
        tapShortcutObservers[actionID]?(spec)
    }

    public func resetShortcutToDefault(for actionID: String) {
        configStore.resetHotkeyToDefault(for: actionID)
        let spec = configStore.hotkey(for: actionID)
        if actionHandlers[actionID] != nil {
            rebindCarbon(id: actionID)
        }
        tapShortcutObservers[actionID]?(spec)
    }

    public func rebindAllActive() {
        for id in actionHandlers.keys {
            rebindCarbon(id: id)
        }
        for (id, observer) in tapShortcutObservers {
            observer(configStore.hotkey(for: id))
        }
    }

    public func suspendForRecording() {
        guard !isSuspended else { return }
        isSuspended = true
        carbonEngine.suspend()
    }

    public func resumeAfterRecording() {
        guard isSuspended else { return }
        isSuspended = false
        let failed = carbonEngine.resume()
        updateFailures(failedCarbonIDs: failed)
    }

    private func updateFailures(failedCarbonIDs: Set<UInt32>) {
        var next: Set<String> = []
        for (actionID, cid) in carbonIDs where failedCarbonIDs.contains(cid) {
            next.insert(actionID)
        }
        if next != registrationFailures {
            registrationFailures = next
        }
    }

    private func rebindCarbon(id: String) {
        if let existing = carbonIDs.removeValue(forKey: id) {
            carbonEngine.unregister(id: existing)
        }
        guard let handler = actionHandlers[id],
              let spec = configStore.hotkey(for: id) else {
            registrationFailures.remove(id)
            return
        }
        let cid = carbonEngine.register(spec: spec, handler: handler)
        carbonIDs[id] = cid
        if carbonEngine.didFail(cid) {
            registrationFailures.insert(id)
        } else {
            registrationFailures.remove(id)
        }
    }

    public func conflictDescription(for actionID: String) -> String? {
        guard let spec = configStore.hotkey(for: actionID) else { return nil }
        if registrationFailures.contains(actionID) {
            return String(localized: "Conflicts with another app; macOS refused this shortcut")
        }
        return conflictDescription(for: spec, excludingActionID: actionID)
    }

    public func conflictDescription(for spec: HotkeySpec, excludingActionID: String? = nil) -> String? {
        for other in descriptors where other.id != excludingActionID {
            if configStore.isModuleEnabled(other.moduleID),
               configStore.hotkey(for: other.id) == spec {
                return String(localized: "Conflicts with \(other.moduleName) (\(other.actionTitle))")
            }
        }
        if let sys = systemHotkeys.first(where: { $0.spec == spec }) {
            return String(localized: "Used by macOS: \(sys.systemName)")
        }
        return nil
    }

    public func allActiveConflicts() -> [HotkeyConflictReport] {
        var reports: [HotkeyConflictReport] = []
        for desc in descriptors where configStore.isModuleEnabled(desc.moduleID) {
            guard let spec = configStore.hotkey(for: desc.id),
                  let reason = conflictDescription(for: desc.id) else { continue }
            reports.append(HotkeyConflictReport(
                actionID: desc.id,
                moduleName: desc.moduleName,
                actionTitle: desc.actionTitle,
                spec: spec,
                reason: reason
            ))
        }
        return reports
    }
}
