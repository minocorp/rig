import Foundation
import ServiceManagement
import Synchronization
import Testing
@testable import CoreKit

/// An `SMAppService` stand-in: `register()` moves to `statusAfterRegister` or throws.
private final class FakeLoginItem: LoginItemService, Sendable {
    struct State {
        var status: SMAppService.Status
        var statusAfterRegister: SMAppService.Status
        var registerFails = false
        var registers = 0
        var unregisters = 0
    }

    struct Failure: Error {}

    let state: Mutex<State>

    init(_ status: SMAppService.Status, afterRegister: SMAppService.Status = .enabled, registerFails: Bool = false) {
        state = Mutex(State(status: status, statusAfterRegister: afterRegister, registerFails: registerFails))
    }

    var status: SMAppService.Status { state.withLock { $0.status } }
    var registers: Int { state.withLock { $0.registers } }
    var unregisters: Int { state.withLock { $0.unregisters } }

    func register() throws {
        let fails = state.withLock { s -> Bool in
            s.registers += 1
            if s.registerFails { return true }
            s.status = s.statusAfterRegister
            return false
        }
        if fails { throw Failure() }
    }

    func unregister() throws {
        state.withLock {
            $0.unregisters += 1
            $0.status = .notRegistered
        }
    }
}

private func temporaryPaths() throws -> RigPaths {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("rig-agent-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return RigPaths(applicationSupport: url)
}

@Suite("Supervisor agent migration (§13)")
struct SupervisorAgentMigrationTests {
    let appPath = "/Applications/Rig.app"

    @Test func movesLaunchAtLoginToTheAgentOnceItIsEnabled() throws {
        let paths = try temporaryPaths()
        defer { try? FileManager.default.removeItem(at: paths.applicationSupport) }
        let mainApp = FakeLoginItem(.enabled)
        let agent = FakeLoginItem(.notFound)

        #expect(SupervisorAgent.migrateIfNeeded(paths: paths, appPath: appPath, mainApp: mainApp, agent: agent))
        #expect(agent.status == .enabled)
        #expect(mainApp.status == .notRegistered)
        let policy = SupervisorPolicyStore.load(paths.supervisorPolicy)
        #expect(policy.launchAtLogin)
        #expect(policy.migratedFromMainApp == true)
        #expect(policy.migratedAppPaths == [appPath])
    }

    @Test func keepsTheOldLoginItemWhenTheAgentCannotBeRegistered() throws {
        let paths = try temporaryPaths()
        defer { try? FileManager.default.removeItem(at: paths.applicationSupport) }
        let mainApp = FakeLoginItem(.enabled)
        // For example, the user turned Rig off under Allow in the Background.
        let agent = FakeLoginItem(.requiresApproval, registerFails: true)

        #expect(SupervisorAgent.migrateIfNeeded(paths: paths, appPath: appPath, mainApp: mainApp, agent: agent))
        #expect(mainApp.status == .enabled, "Rig must still open at login")
        #expect(mainApp.unregisters == 0)
        let policy = SupervisorPolicyStore.load(paths.supervisorPolicy)
        #expect(policy.migratedFromMainApp == false)
        #expect(policy.migratedAppPaths == [appPath])

        // Done once per bundle: no registering again on every launch.
        #expect(!SupervisorAgent.migrateIfNeeded(paths: paths, appPath: appPath, mainApp: mainApp, agent: agent))
        #expect(agent.registers == 1)
    }

    @Test func keepsTheOldLoginItemWhenTheAgentNeedsApproval() throws {
        let paths = try temporaryPaths()
        defer { try? FileManager.default.removeItem(at: paths.applicationSupport) }
        let mainApp = FakeLoginItem(.enabled)
        let agent = FakeLoginItem(.notRegistered, afterRegister: .requiresApproval)

        SupervisorAgent.migrateIfNeeded(paths: paths, appPath: appPath, mainApp: mainApp, agent: agent)
        #expect(mainApp.status == .enabled)
        #expect(SupervisorPolicyStore.load(paths.supervisorPolicy).migratedFromMainApp == false)
    }

    @Test func theToggleRetiresAKeptOldLoginItem() throws {
        let paths = try temporaryPaths()
        defer { try? FileManager.default.removeItem(at: paths.applicationSupport) }

        // Turning it off removes the old item, whatever the agent's state.
        let mainApp = FakeLoginItem(.enabled)
        try SupervisorAgent.setLaunchAtLogin(false, paths: paths, mainApp: mainApp, agent: FakeLoginItem(.requiresApproval, registerFails: true))
        #expect(mainApp.status == .notRegistered)
        #expect(SupervisorPolicyStore.load(paths.supervisorPolicy).launchAtLogin == false)

        // Turning it on removes it only once the agent is enabled.
        let kept = FakeLoginItem(.enabled)
        #expect(throws: (any Error).self) {
            try SupervisorAgent.setLaunchAtLogin(true, paths: paths, mainApp: kept, agent: FakeLoginItem(.requiresApproval, registerFails: true))
        }
        #expect(kept.status == .enabled)

        let agent = FakeLoginItem(.notRegistered)
        try SupervisorAgent.setLaunchAtLogin(true, paths: paths, mainApp: kept, agent: agent)
        #expect(agent.status == .enabled)
        #expect(kept.status == .notRegistered)
        #expect(SupervisorPolicyStore.load(paths.supervisorPolicy).launchAtLogin)
    }
}
