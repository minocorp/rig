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
        case .notRegistered: return String(localized: "Not Installed")
        case .requiresApproval: return String(localized: "Approval Needed")
        case .enabled: return String(localized: "Active")
        case .notFound: return String(localized: "Unavailable")
        }
    }
}

/// The app's side of RigSystemHelper. Calls go through `XPCClient` (§6.2): 3 s timeouts,
/// one retry on interruption, identity-checked invalidation, no double resume (D9).
///
/// The helper scopes the sleep hold to this connection (§5.3). If the connection is reset
/// while Rig wants sleep disabled (the helper restarted, for example), the hold is sent again.
@MainActor
@Observable
public final class PrivilegedHelperManager {
    public private(set) var status: HelperInstallStatus = .notRegistered
    public private(set) var lastError: String?
    public private(set) var health: XPCHealth = .ok

    @ObservationIgnored private let service = SMAppService.daemon(plistName: RigXPCServiceName.systemHelperPlist)
    @ObservationIgnored private var wantsSleepDisabled = false
    @ObservationIgnored private lazy var client: XPCClient<any RigSystemHelperProtocol> = makeClient()

    public init() {
        refreshStatus()
    }

    private func makeClient() -> XPCClient<any RigSystemHelperProtocol> {
        XPCClient<any RigSystemHelperProtocol>(
            machServiceName: RigXPCServiceName.systemHelper,
            options: .privileged,
            onHealthChange: { [weak self] health in
                Task { @MainActor [weak self] in self?.health = health }
            },
            onConnectionReset: { [weak self] in
                Task { @MainActor [weak self] in await self?.reassertHold() }
            },
            interface: { NSXPCInterface(with: RigSystemHelperProtocol.self) }
        )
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
        let ok: Bool? = try? await client.call("ping") { proxy, reply in
            proxy.ping { ok, _ in reply(ok) }
        }
        return ok ?? false
    }

    public func setClamshellSleepDisabled(_ disabled: Bool) async -> (Bool, String?) {
        refreshStatus()
        wantsSleepDisabled = disabled
        guard status == .enabled else {
            return (false, String(localized: "The Rig helper is not enabled."))
        }
        do {
            let reply: HelperReply = try await client.call("setClamshellSleepDisabled", policy: .latestWins) { proxy, reply in
                proxy.setClamshellSleepDisabled(disabled) { ok, message in reply(HelperReply(ok: ok, message: message)) }
            }
            lastError = reply.ok ? nil : reply.message
            return (reply.ok, reply.message)
        } catch {
            let message = String(localized: "The Rig helper did not answer (\(String(describing: error))).")
            lastError = message
            return (false, message)
        }
    }

    public func getClamshellSleepDisabled() async -> Bool {
        refreshStatus()
        guard status == .enabled else { return false }
        let disabled: Bool? = try? await client.call("getClamshellSleepDisabled") { proxy, reply in
            proxy.getClamshellSleepDisabled { reply($0) }
        }
        return disabled ?? false
    }

    /// Drops the connection. The helper releases this connection's hold right away.
    public func invalidateConnection() {
        wantsSleepDisabled = false
        client.invalidate()
    }

    private func reassertHold() async {
        guard wantsSleepDisabled, status == .enabled else { return }
        RigLog.xpc.info("helper connection reset while holding disablesleep; holding again")
        _ = await setClamshellSleepDisabled(true)
    }
}

private struct HelperReply: Sendable {
    let ok: Bool
    let message: String?
}
