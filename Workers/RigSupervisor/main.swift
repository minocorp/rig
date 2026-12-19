import Foundation
import os
import RecoveryKit
import RigIPC

/// One exported object per connection, so requests know the caller's pid from the
/// connection (its audit token), not from what it claims.
final class SupervisorService: NSObject, RigSupervisorProtocol, @unchecked Sendable {
    private let pid: pid_t
    private let supervisor: Supervisor

    init(pid: pid_t, supervisor: Supervisor) {
        self.pid = pid
        self.supervisor = supervisor
    }

    func hello(pid claimed: Int32, build: String, reply: @escaping @Sendable (Data?) -> Void) {
        let pid = pid
        DispatchQueue.main.async {
            // rig-allow: assume-isolated dispatched to the main queue
            let answer = MainActor.assumeIsolated { self.supervisor.hello(pid: pid, claimedPID: claimed, build: build) }
            reply(try? RigSupervisorCoding.encoder.encode(answer))
        }
    }

    func goodbye(reason: String, reply: @escaping @Sendable (Bool) -> Void) {
        let pid = pid
        DispatchQueue.main.async {
            // rig-allow: assume-isolated dispatched to the main queue
            reply(MainActor.assumeIsolated { self.supervisor.goodbye(pid: pid, reason: reason) })
        }
    }

    func clearQuarantine(moduleID: String, reply: @escaping @Sendable (Bool) -> Void) {
        DispatchQueue.main.async {
            // rig-allow: assume-isolated dispatched to the main queue
            reply(MainActor.assumeIsolated { self.supervisor.clearQuarantine(moduleID: moduleID) })
        }
    }

    func exitSafeMode(reply: @escaping @Sendable (Bool) -> Void) {
        DispatchQueue.main.async {
            // rig-allow: assume-isolated dispatched to the main queue
            reply(MainActor.assumeIsolated { self.supervisor.exitSafeMode() })
        }
    }
}

final class SupervisorListenerDelegate: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    private let supervisor: Supervisor

    init(supervisor: Supervisor) {
        self.supervisor = supervisor
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        #if DEBUG
        // Debug builds are ad-hoc or development signed; Crash Lab E2E runs use them.
        #else
        // Checked by the system against the caller's audit token (§5.3, D6).
        newConnection.setCodeSigningRequirement(RigXPCServiceName.appClientRequirement)
        #endif
        let pid = newConnection.processIdentifier
        newConnection.exportedInterface = NSXPCInterface(with: RigSupervisorProtocol.self)
        newConnection.exportedObject = SupervisorService(pid: pid, supervisor: supervisor)
        newConnection.invalidationHandler = {
            // Only a hint; NOTE_EXIT decides (§2.2).
            log.debug("connection from pid \(pid) invalidated")
        }
        newConnection.resume()
        return true
    }
}

let supervisor = Supervisor(env: .current())
let listenerDelegate = SupervisorListenerDelegate(supervisor: supervisor)
let listener = NSXPCListener(machServiceName: RigXPCServiceName.supervisor)
listener.delegate = listenerDelegate
listener.resume()
supervisor.start()
RunLoop.main.run()
