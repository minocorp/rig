import Foundation
import SwiftUI

public enum SystemPermission: String, Codable, Hashable, Sendable, CaseIterable {
    case accessibility
    case screenRecording

    public var displayName: String {
        switch self {
        case .accessibility: return "Accessibility"
        case .screenRecording: return "Screen Recording"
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
    public static let menuBar = "menuBar"
    public static let systemMonitor = "systemMonitor"
    public static let display = "display"
    public static let input = "input"
    public static let keepAwake = "keepAwake"
    public static let quickToggles = "quickToggles"
}

@MainActor
public protocol UtilityModule: AnyObject {
    var id: String { get }
    var name: String { get }
    var summary: String { get }
    var requiredPermissions: Set<SystemPermission> { get }
    var optionalPermissions: Set<SystemPermission> { get }

    func start(context: ModuleContext) async throws
    func stop() async
    func reloadConfig(context: ModuleContext) async
    func makeSettingsView(context: ModuleContext) -> AnyView
    func makeControlCenterSection(context: ModuleContext) -> AnyView?
}

public extension UtilityModule {
    var optionalPermissions: Set<SystemPermission> { [] }
    func reloadConfig(context: ModuleContext) async {}
    func makeControlCenterSection(context: ModuleContext) -> AnyView? { nil }
}

@MainActor
public final class ModuleContext {
    public let configStore: ConfigStore
    public let permissionCenter: PermissionCenter
    public let hotkeyRegistry: HotkeyRegistry
    public let inputTap: DedicatedInputTap
    public let scopedTap: ScopedEventTap
    public weak var host: ModuleHost?

    public init(
        configStore: ConfigStore,
        permissionCenter: PermissionCenter,
        hotkeyRegistry: HotkeyRegistry,
        inputTap: DedicatedInputTap,
        scopedTap: ScopedEventTap,
        host: ModuleHost? = nil
    ) {
        self.configStore = configStore
        self.permissionCenter = permissionCenter
        self.hotkeyRegistry = hotkeyRegistry
        self.inputTap = inputTap
        self.scopedTap = scopedTap
        self.host = host
    }
}
