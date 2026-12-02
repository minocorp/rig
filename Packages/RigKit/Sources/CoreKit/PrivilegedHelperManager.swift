import Foundation
import Observation
import ServiceManagement
import RigIPC

public enum HelperInstallStatus: String, Sendable, Equatable {
    case notRegistered
    case requiresApproval
    case enabled
    case notFound

    public var displayLabel: String {
        switch self {
        case .notRegistered: return "Not Installed"
        case .requiresApproval: return "Approval Needed"
        case .enabled: return "Active"
        case .notFound: return "Unavailable"
        }
    }
}

@MainActor
@Observable
public final class PrivilegedHelperManager {
    public private(set) var status: HelperInstallStatus = .notRegistered
    public private(set) var lastError: String?

    private let service = SMAppService.daemon(plistName: RigXPCServiceName.systemHelperPlist)
    private var connection: NSXPCConnection?

    public init() {
        refreshStatus()
    }

    public func refreshStatus() {
        switch service.status {
        case .enabled:
            status = .enabled
        case .requiresApproval:
            status = .requiresApproval
        case .notRegistered:
            status = .notRegistered
        case .notFound:
            status = .notFound
        @unknown default:
            status = .notFound
        }
    }

    public func installOrApprove() {
        do {
            try service.register()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        refreshStatus()
        if status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    public func uninstall() async {
        invalidateConnection()
        do {
            try await service.unregister()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        refreshStatus()
    }

    public func ping() async -> Bool {
        guard status == .enabled else { return false }
        return await withCheckedContinuation { continuation in
            guard let proxy = remoteProxy(onError: {
                continuation.resume(returning: false)
            }) else {
                continuation.resume(returning: false)
                return
            }
            proxy.ping { ok, _ in
                continuation.resume(returning: ok)
            }
        }
    }

    public func setClamshellSleepDisabled(_ disabled: Bool) async -> (Bool, String?) {
        refreshStatus()
        guard status == .enabled else {
            return (false, "System Helper is not enabled.")
        }
        return await withCheckedContinuation { continuation in
            guard let proxy = remoteProxy(onError: {
                continuation.resume(returning: (false, "Could not connect to System Helper."))
            }) else {
                continuation.resume(returning: (false, "Could not connect to System Helper."))
                return
            }
            proxy.setClamshellSleepDisabled(disabled) { ok, message in
                continuation.resume(returning: (ok, message))
            }
        }
    }

    public func getClamshellSleepDisabled() async -> Bool {
        refreshStatus()
        guard status == .enabled else { return false }
        return await withCheckedContinuation { continuation in
            guard let proxy = remoteProxy(onError: {
                continuation.resume(returning: false)
            }) else {
                continuation.resume(returning: false)
                return
            }
            proxy.getClamshellSleepDisabled { disabled in
                continuation.resume(returning: disabled)
            }
        }
    }

    public func invalidateConnection() {
        connection?.invalidate()
        connection = nil
    }

    private func remoteProxy(onError: @escaping @Sendable () -> Void) -> RigSystemHelperProtocol? {
        if connection == nil {
            let conn = NSXPCConnection(machServiceName: RigXPCServiceName.systemHelper, options: .privileged)
            conn.remoteObjectInterface = NSXPCInterface(with: RigSystemHelperProtocol.self)
            conn.invalidationHandler = { [weak self] in
                Task { @MainActor [weak self] in
                    self?.connection = nil
                }
            }
            conn.interruptionHandler = { [weak self] in
                Task { @MainActor [weak self] in
                    self?.connection = nil
                }
            }
            conn.resume()
            connection = conn
        }
        return connection?.remoteObjectProxyWithErrorHandler { _ in
            onError()
        } as? RigSystemHelperProtocol
    }
}
