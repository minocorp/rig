import AppKit
import ApplicationServices
import CoreGraphics
import Observation

@MainActor
@Observable
public final class PermissionCenter {
    private static let wasAccessibilityGrantedKey = "rig.wasAccessibilityGranted"

    public private(set) var accessibilityGranted: Bool = false
    public private(set) var postEventGranted: Bool = false
    public private(set) var screenRecordingGranted: Bool = false
    public private(set) var accessibilityLooksStale: Bool = false

    public var onAccessibilityRevoked: (() -> Void)?
    public var onPermissionsChanged: (() -> Void)?

    private var pollTimer: Timer?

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
        }
    }

    public func missingPermissions(for required: Set<SystemPermission>) -> Set<SystemPermission> {
        Set(required.filter { !isGranted($0) })
    }

    public func refresh() {
        let prevAX = accessibilityGranted
        let prevScreen = screenRecordingGranted

        let ax = AXIsProcessTrusted()
        let post = CGPreflightPostEventAccess()
        let screen = CGPreflightScreenCaptureAccess()

        accessibilityGranted = ax
        postEventGranted = post
        screenRecordingGranted = screen

        if ax {
            UserDefaults.standard.set(true, forKey: Self.wasAccessibilityGrantedKey)
            accessibilityLooksStale = false
        } else if UserDefaults.standard.bool(forKey: Self.wasAccessibilityGrantedKey) {
            accessibilityLooksStale = true
        }

        if prevAX && !ax {
            onAccessibilityRevoked?()
        }
        if prevAX != ax || prevScreen != screen {
            onPermissionsChanged?()
        }
    }

    public func startMonitoring(interval: TimeInterval = 1.0) {
        stopMonitoring()
        pollTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
    }

    public func stopMonitoring() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    public func request(_ permission: SystemPermission) {
        switch permission {
        case .accessibility:
            let options: NSDictionary = ["AXTrustedCheckOptionPrompt": true]
            _ = AXIsProcessTrustedWithOptions(options)
            openSystemSettings(for: .accessibility)
        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
            openSystemSettings(for: .screenRecording)
        }
        refresh()
    }

    public func openSystemSettings(for permission: SystemPermission) {
        let urlString: String
        switch permission {
        case .accessibility:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case .screenRecording:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        }
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }

    public func relaunchApplication() {
        let bundleURL = Bundle.main.bundleURL
        Self.openAndTerminate(bundleURL: bundleURL)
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
