import Foundation
import SwiftUI
@_exported import RigIPC

public enum ModuleCategory: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case windows
    case captureAndClipboard
    case hardwareAndAudio
    case systemAndBar
    case inputAndTweaks

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .windows: return "Windows"
        case .captureAndClipboard: return "Capture & Clipboard"
        case .hardwareAndAudio: return "Hardware & Audio"
        case .systemAndBar: return "System & Menu Bar"
        case .inputAndTweaks: return "Input & Tweaks"
        }
    }

    public var symbolName: String {
        switch self {
        case .windows: return "macwindow.on.rectangle"
        case .captureAndClipboard: return "camera.viewfinder"
        case .hardwareAndAudio: return "slider.horizontal.3"
        case .systemAndBar: return "menubar.rectangle"
        case .inputAndTweaks: return "keyboard"
        }
    }
}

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
        case .systemHelper: return "System Helper (Root)"
        }
    }

    public var explanation: String {
        switch self {
        case .accessibility:
            return "Move and resize windows, inspect open windows, and handle keyboard or mouse shortcuts."
        case .screenRecording:
            return "Capture screenshots, run area OCR, record screen clips, and render live window thumbnails."
        case .audioCapture:
            return "Adjust per-app volume and route individual app audio without installing virtual audio drivers."
        case .inputMonitoring:
            return "Intercept low-level keyboard and mouse events for smooth scrolling, Hyperkey, and input rules."
        case .fullDiskAccess:
            return "Scan protected Library containers when deeply uninstalling applications."
        case .systemHelper:
            return "Optional privileged background daemon for closed-display (clamshell) sleep override."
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

@MainActor
public protocol UtilityModule: AnyObject {
    var id: String { get }
    var name: String { get }
    var summary: String { get }
    var category: ModuleCategory { get }
    var symbolName: String { get }
    var keywords: [String] { get }
    var requiredPermissions: Set<SystemPermission> { get }
    var optionalPermissions: Set<SystemPermission> { get }
    var defaultHotkeys: [String: HotkeySpec] { get }
    var hotkeyDescriptors: [HotkeyDescriptor] { get }
    var supportsControlCenter: Bool { get }
    var defaultControlCenterPinned: Bool { get }

    func start(context: ModuleContext) async throws
    func stop() async
    func reloadConfig(context: ModuleContext) async
    func makeSettingsView(context: ModuleContext) -> AnyView
    func makeControlCenterSection(context: ModuleContext) -> AnyView?
}

public extension UtilityModule {
    var keywords: [String] { [] }
    var optionalPermissions: Set<SystemPermission> { [] }
    var defaultHotkeys: [String: HotkeySpec] { [:] }
    var hotkeyDescriptors: [HotkeyDescriptor] { [] }
    var supportsControlCenter: Bool { false }
    var defaultControlCenterPinned: Bool { false }
    func reloadConfig(context: ModuleContext) async {}
    func makeControlCenterSection(context: ModuleContext) -> AnyView? { nil }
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
