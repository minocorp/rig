#if DEBUG
import AppKit
import CoreKit

/// Crash Lab without clicking through Settings, for automated E2E runs in a VM (§14).
/// Debug builds only; compiled out of Release.
///
/// - Distributed notification `ai.minocorp.rig.crashlab` with userInfo
///   `{"action": "<name>"}`.
/// - Launch argument `--crash-lab <name>`, fired about 3 seconds after boot.
///
/// Both turn Crash Lab on if needed and run the same code as its buttons, without the
/// confirmation. Names: timerTrap, queueTrap, objcException, mainHang5s, slowKeyHandler,
/// effectThenTrap.
@MainActor
final class CrashLabTrigger: NSObject {
    static let notificationName = Notification.Name("ai.minocorp.rig.crashlab")
    static let moduleID = "crashLab"

    private let host: ModuleHost
    private let log = RigLog.logger("crashLab")

    init(host: ModuleHost) {
        self.host = host
        super.init()
    }

    /// Call after `host.boot()`.
    func start(arguments: [String] = CommandLine.arguments) {
        // Delivered even while Rig, an accessory app, is never active.
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(received(_:)),
            name: Self.notificationName,
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        if let index = arguments.firstIndex(of: "--crash-lab"), arguments.indices.contains(index + 1) {
            let action = arguments[index + 1]
            log.notice("--crash-lab \(action, privacy: .public): running in 3 s")
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                await self?.run(action)
            }
        }
    }

    @objc private nonisolated func received(_ note: Notification) {
        let action = note.userInfo?["action"] as? String ?? ""
        Task { @MainActor [weak self] in
            self?.log.notice("crash lab notification: \(action, privacy: .public)")
            await self?.run(action)
        }
    }

    func run(_ action: String) async {
        let names = (host.module(id: Self.moduleID) as? any CrashLabActionPerforming).map { type(of: $0).crashLabActionNames } ?? []
        guard names.contains(action) else {
            log.error("unknown Crash Lab action \(action, privacy: .public); expected one of \(names.joined(separator: ", "), privacy: .public)")
            return
        }
        if !host.state(for: Self.moduleID).isRunning {
            await host.setModuleEnabled(Self.moduleID, enabled: true)
        }
        guard host.state(for: Self.moduleID).isRunning,
              let lab = host.module(id: Self.moduleID) as? any CrashLabActionPerforming else {
            log.error("Crash Lab is not running (\(String(describing: self.host.state(for: Self.moduleID)), privacy: .public)); \(action, privacy: .public) skipped")
            return
        }
        let ran = await lab.performCrashLabAction(named: action)
        log.notice("Crash Lab \(action, privacy: .public): \(ran ? "started" : "failed", privacy: .public)")
    }
}
#endif
