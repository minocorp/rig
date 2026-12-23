import Foundation
import SwiftUI
@_exported import RigIPC

public enum SystemPermission: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case accessibility
    case screenRecording
    case audioCapture
    case inputMonitoring
    case fullDiskAccess
    case systemHelper

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .accessibility: return String(localized: "Accessibility")
        case .screenRecording: return String(localized: "Screen Recording")
        case .audioCapture: return String(localized: "System Audio Recording")
        case .inputMonitoring: return String(localized: "Input Monitoring")
        case .fullDiskAccess: return String(localized: "Full Disk Access")
        case .systemHelper: return String(localized: "Rig Helper")
        }
    }

    public var symbolName: String {
        switch self {
        case .accessibility: return "accessibility"
        case .screenRecording: return "rectangle.dashed.badge.record"
        case .audioCapture: return "waveform"
        case .inputMonitoring: return "keyboard"
        case .fullDiskAccess: return "internaldrive"
        case .systemHelper: return "lock.shield"
        }
    }
}

/// How a running module is doing. Degraded means it runs but part of it does not work, for
/// example a blocked call timed out or an input handler was suspended.
public enum ModuleHealth: Equatable, Sendable {
    case ok
    case degraded(String)

    public var isDegraded: Bool {
        if case .degraded = self { return true }
        return false
    }
}

public enum ModuleFailureReason: Equatable, Sendable, CustomStringConvertible {
    case startTimeout
    case stopTimeout
    case threw(String)

    public var description: String {
        switch self {
        case .startTimeout: return String(localized: "Did not finish starting within 10 seconds")
        case .stopTimeout: return String(localized: "Did not finish stopping within 10 seconds")
        case .threw(let message): return message
        }
    }
}

/// A module's state as the host sees it (§3.3).
public enum ModuleState: Equatable, Sendable {
    case off
    case starting
    case running(ModuleHealth)
    case needsPermission(Set<SystemPermission>)
    /// `nextRetry` is nil once automatic retries are used up; the user retries by hand.
    case failed(reason: ModuleFailureReason, nextRetry: Date?)
    /// Crashed repeatedly; the supervisor keeps it off until the user turns it back on.
    case quarantined(CrashSummary)
    /// Rig is in safe mode; no module runs until the user leaves it.
    case safeMode

    public var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    public var health: ModuleHealth? {
        if case .running(let health) = self { return health }
        return nil
    }
}

public enum RigModuleID {
    public static let windowManager = "windowManager"
    public static let windowSwitcher = "windowSwitcher"
    public static let screenCapture = "screenCapture"
    public static let clipboard = "clipboard"
    public static let audioControl = "audioControl"
    public static let display = "display"
    public static let keepAwake = "keepAwake"
    public static let menuBar = "menuBar"
    public static let systemMonitor = "systemMonitor"
    public static let appUninstaller = "appUninstaller"
    public static let input = "input"
    public static let macosTweaks = "macosTweaks"
}

public struct ControlCenterItem: Identifiable {
    public enum Width: Sendable {
        case half
        case full
    }

    public let id: String
    public let width: Width
    public let view: AnyView

    public init(id: String, width: Width = .half, @ViewBuilder content: () -> some View) {
        self.id = id
        self.width = width
        self.view = AnyView(content())
    }
}

/// What the host needs to know about a module before it runs (§3.1).
public struct ModuleDescriptor: Sendable, Equatable {
    public let id: String
    public let name: String
    /// One line on what the module does, for onboarding and Settings.
    public let summary: String
    public let symbolName: String
    public let requiredPermissions: Set<SystemPermission>
    public let optionalPermissions: Set<SystemPermission>
    /// Event tap lanes the module registers handlers on (§4).
    public let inputLanes: Set<InputLane>
    /// Persistent system changes the module may own (§5).
    public let effects: Set<SystemEffectKind>
    public let supportsControlCenter: Bool

    public init(
        id: String,
        name: LocalizedStringResource,
        summary: LocalizedStringResource = "",
        symbolName: String,
        requiredPermissions: Set<SystemPermission> = [],
        optionalPermissions: Set<SystemPermission> = [],
        inputLanes: Set<InputLane> = [],
        effects: Set<SystemEffectKind> = [],
        supportsControlCenter: Bool = false
    ) {
        self.id = id
        self.name = String(localized: name)
        self.summary = String(localized: summary)
        self.symbolName = symbolName
        self.requiredPermissions = requiredPermissions
        self.optionalPermissions = optionalPermissions
        self.inputLanes = inputLanes
        self.effects = effects
        self.supportsControlCenter = supportsControlCenter
    }
}

/// A feature module (§3.1). Every start gets a fresh `ModuleRuntime`; resources made
/// through it are released when it closes (stop, failed start, quarantine), and callbacks
/// of a closed runtime never run.
@MainActor
public protocol UtilityModule: AnyObject, Sendable {
    static var descriptor: ModuleDescriptor { get }

    var defaultHotkeys: [String: HotkeySpec] { get }
    var hotkeyDescriptors: [HotkeyDescriptor] { get }

    func start(_ rt: ModuleRuntime) async throws
    /// Optional. Runs before the runtime closes; the runtime releases what it made anyway.
    func willStop(_ rt: ModuleRuntime) async
    func configDidChange(_ rt: ModuleRuntime) async
    /// Works whether or not the module is running.
    func makeSettingsView(_ ctx: ModuleSettingsContext) -> AnyView
    func makeControls(_ ctx: ModuleSettingsContext) -> [ControlCenterItem]
}

public extension UtilityModule {
    var descriptor: ModuleDescriptor { Self.descriptor }
    var id: String { Self.descriptor.id }
    var name: String { Self.descriptor.name }
    var summary: String { Self.descriptor.summary }
    var symbolName: String { Self.descriptor.symbolName }
    var requiredPermissions: Set<SystemPermission> { Self.descriptor.requiredPermissions }
    var optionalPermissions: Set<SystemPermission> { Self.descriptor.optionalPermissions }
    var supportsControlCenter: Bool { Self.descriptor.supportsControlCenter }

    var defaultHotkeys: [String: HotkeySpec] { [:] }
    var hotkeyDescriptors: [HotkeyDescriptor] { [] }
    func willStop(_ rt: ModuleRuntime) async {}
    func configDidChange(_ rt: ModuleRuntime) async {}
    func makeControls(_ ctx: ModuleSettingsContext) -> [ControlCenterItem] { [] }
}

/// What settings views and Control Center items get. It works without a running module.
@MainActor
public final class ModuleSettingsContext {
    public let configStore: ConfigStore
    public let permissionCenter: PermissionCenter
    public let hotkeyRegistry: HotkeyRegistry
    public let helperManager: PrivilegedHelperManager
    public weak var host: ModuleHost?

    public init(
        configStore: ConfigStore,
        permissionCenter: PermissionCenter,
        hotkeyRegistry: HotkeyRegistry,
        helperManager: PrivilegedHelperManager,
        host: ModuleHost? = nil
    ) {
        self.configStore = configStore
        self.permissionCenter = permissionCenter
        self.hotkeyRegistry = hotkeyRegistry
        self.helperManager = helperManager
        self.host = host
    }
}

/// Temporary, for modules not yet ported to the runtime API (phase B). The event tap is no
/// longer reachable from here; input goes through `rt.input`.
public typealias ModuleContext = ModuleSettingsContext
