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
        case .accessibility: return "Accessibility"
        case .screenRecording: return "Screen Recording"
        case .audioCapture: return "System Audio Recording"
        case .inputMonitoring: return "Input Monitoring"
        case .fullDiskAccess: return "Full Disk Access"
        case .systemHelper: return "Rig Helper"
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

public enum ModuleState: Equatable, Sendable {
    case stopped
    case running
    case needsPermission(Set<SystemPermission>)
    case circuitOpen(String)
    case error(String)

    public var isRunning: Bool {
        if case .running = self { return true }
        return false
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

@MainActor
public protocol UtilityModule: AnyObject {
    var id: String { get }
    var name: String { get }
    var symbolName: String { get }
    var requiredPermissions: Set<SystemPermission> { get }
    var optionalPermissions: Set<SystemPermission> { get }
    var defaultHotkeys: [String: HotkeySpec] { get }
    var hotkeyDescriptors: [HotkeyDescriptor] { get }
    var supportsControlCenter: Bool { get }

    func start(context: ModuleContext) async throws
    func stop() async
    func reloadConfig(context: ModuleContext) async
    func makeSettingsView(context: ModuleContext) -> AnyView
    func makeControls(context: ModuleContext) -> [ControlCenterItem]
}

public extension UtilityModule {
    var optionalPermissions: Set<SystemPermission> { [] }
    var defaultHotkeys: [String: HotkeySpec] { [:] }
    var hotkeyDescriptors: [HotkeyDescriptor] { [] }
    var supportsControlCenter: Bool { false }
    func reloadConfig(context: ModuleContext) async {}
    func makeControls(context: ModuleContext) -> [ControlCenterItem] { [] }
}

@MainActor
public final class ModuleContext {
    public let configStore: ConfigStore
    public let permissionCenter: PermissionCenter
    public let hotkeyRegistry: HotkeyRegistry
    public let eventTap: EventTapEngine
    public let helperManager: PrivilegedHelperManager
    public weak var host: ModuleHost?

    public init(
        configStore: ConfigStore,
        permissionCenter: PermissionCenter,
        hotkeyRegistry: HotkeyRegistry,
        eventTap: EventTapEngine,
        helperManager: PrivilegedHelperManager,
        host: ModuleHost? = nil
    ) {
        self.configStore = configStore
        self.permissionCenter = permissionCenter
        self.hotkeyRegistry = hotkeyRegistry
        self.eventTap = eventTap
        self.helperManager = helperManager
        self.host = host
    }
}
