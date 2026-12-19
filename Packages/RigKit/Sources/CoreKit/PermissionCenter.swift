import AppKit
import ApplicationServices
import CoreGraphics
import IOKit.hid
import Observation
import PlatformCBridge
import ServiceManagement

@MainActor
@Observable
public final class PermissionCenter {
    private static let wasAccessibilityGrantedKey = "rig.wasAccessibilityGranted"

    public private(set) var accessibilityGranted: Bool = false
    public private(set) var screenRecordingGranted: Bool = false
    public private(set) var audioCaptureGranted: Bool = false
    public private(set) var inputMonitoringGranted: Bool = false
    public private(set) var fullDiskAccessGranted: Bool = false
    public private(set) var systemHelperGranted: Bool = false
    public private(set) var accessibilityLooksStale: Bool = false
    /// macOS 27.3+: the user allowed Rig to control some apps, not all of them.
    public private(set) var accessibilityLimitedToSomeApps: Bool = false

    public var onAccessibilityRevoked: (() -> Void)?
    public var onPermissionsChanged: (() -> Void)?

    private var distributedObserver: NSObjectProtocol?
    private var appActiveObserver: NSObjectProtocol?
    private var activePollTimer: Timer?
    private var activePollSubscribers: Int = 0

    public init() {
        refresh()
    }

    public var hasFullAccessibility: Bool {
        accessibilityGranted
    }

    public func isGranted(_ permission: SystemPermission) -> Bool {
        switch permission {
        case .accessibility: return accessibilityGranted
        case .screenRecording: return screenRecordingGranted
        case .audioCapture: return audioCaptureGranted
        case .inputMonitoring: return inputMonitoringGranted
        case .fullDiskAccess: return fullDiskAccessGranted
        case .systemHelper: return systemHelperGranted
        }
    }

    public func missingPermissions(for required: Set<SystemPermission>) -> Set<SystemPermission> {
        Set(required.filter { !isGranted($0) })
    }

    public func refresh() {
        let prevAX = accessibilityGranted
        let prevScreen = screenRecordingGranted
        let prevAudio = audioCaptureGranted
        let prevInput = inputMonitoringGranted
        let prevFDA = fullDiskAccessGranted
        let prevHelper = systemHelperGranted
        let prevLimited = accessibilityLimitedToSomeApps

        // From macOS 27.3 AXIsProcessTrusted is also true when only some apps are allowed.
        // Rig's features act on whichever app is in front, so they need all apps.
        let ax = RigAXIsTrustedForAllApplications()
        let limited = !ax && AXIsProcessTrusted()
        let screen = CGPreflightScreenCaptureAccess()
        let input = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted || ax
        let audio = Self.checkAudioCapturePermission()
        let fda = Self.checkFullDiskAccess()
        let helper = SMAppService.daemon(plistName: RigXPCServiceName.systemHelperPlist).status == .enabled

        accessibilityGranted = ax
        screenRecordingGranted = screen
        inputMonitoringGranted = input
        audioCaptureGranted = audio
        fullDiskAccessGranted = fda
        systemHelperGranted = helper
        accessibilityLimitedToSomeApps = limited

        if ax {
            UserDefaults.standard.set(true, forKey: Self.wasAccessibilityGrantedKey)
            accessibilityLooksStale = false
        } else if limited {
            accessibilityLooksStale = false
        } else if UserDefaults.standard.bool(forKey: Self.wasAccessibilityGrantedKey) {
            accessibilityLooksStale = true
        }

        if prevAX && !ax {
            onAccessibilityRevoked?()
        }
        if prevAX != ax || prevScreen != screen || prevAudio != audio || prevInput != input || prevFDA != fda || prevHelper != helper || prevLimited != limited {
            onPermissionsChanged?()
        }
    }

    public func startMonitoring() {
        stopMonitoring()
        distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(200))
                self?.refresh()
            }
        }
        appActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
    }

    public func stopMonitoring() {
        if let obs = distributedObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
            distributedObserver = nil
        }
        if let obs = appActiveObserver {
            NotificationCenter.default.removeObserver(obs)
            appActiveObserver = nil
        }
        activePollTimer?.invalidate()
        activePollTimer = nil
        activePollSubscribers = 0
    }

    public func beginActivePolling() {
        activePollSubscribers += 1
        guard activePollTimer == nil else { return }
        activePollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
    }

    public func endActivePolling() {
        activePollSubscribers = max(0, activePollSubscribers - 1)
        if activePollSubscribers == 0 {
            activePollTimer?.invalidate()
            activePollTimer = nil
        }
    }

    public func request(_ permission: SystemPermission) {
        switch permission {
        case .accessibility:
            RigAXPromptForAllApplications()
            openSystemSettings(for: .accessibility)
        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
            openSystemSettings(for: .screenRecording)
        case .inputMonitoring:
            _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
            openSystemSettings(for: .inputMonitoring)
        case .audioCapture:
            openSystemSettings(for: .audioCapture)
        case .fullDiskAccess:
            openSystemSettings(for: .fullDiskAccess)
        case .systemHelper:
            let service = SMAppService.daemon(plistName: RigXPCServiceName.systemHelperPlist)
            try? service.register()
            if service.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            }
        }
        refresh()
    }

    public func openSystemSettings(for permission: SystemPermission) {
        if permission == .systemHelper {
            SMAppService.openSystemSettingsLoginItems()
            return
        }
        let urlString: String
        switch permission {
        case .accessibility:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case .screenRecording:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case .audioCapture:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture"
        case .inputMonitoring:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
        case .fullDiskAccess:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        case .systemHelper:
            return
        }
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }

    public func markAudioCaptureGranted(_ granted: Bool) {
        if audioCaptureGranted != granted {
            audioCaptureGranted = granted
            onPermissionsChanged?()
        }
    }

    public func relaunchApplication() {
        QuitIntent.set(.relaunchForPermission)
        let bundleURL = Bundle.main.bundleURL
        Self.openAndTerminate(bundleURL: bundleURL)
    }

    private nonisolated static func checkFullDiskAccess() -> Bool {
        let protectedPath = NSHomeDirectory() + "/Library/Safari/Bookmarks.plist"
        if FileManager.default.isReadableFile(atPath: protectedPath) {
            return true
        }
        let tccPath = "/Library/Application Support/com.apple.TCC/TCC.db"
        return FileManager.default.isReadableFile(atPath: tccPath)
    }

    private nonisolated static func checkAudioCapturePermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    private nonisolated static func openAndTerminate(bundleURL: URL) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: configuration) { _, _ in
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        }
    }
}
