import Foundation
import os
import RigIPC

private let log = Logger(subsystem: "ai.minocorp.rig", category: "system-helper")

/// Runs pmset with a hard timeout.
enum PMSet {
    struct Result {
        let status: Int32
        let stdout: String
        let stderr: String
        var succeeded: Bool { status == 0 }
    }

    static func run(_ arguments: [String], timeout: TimeInterval = 10) -> Result {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        task.arguments = arguments
        let out = Pipe()
        let err = Pipe()
        task.standardOutput = out
        task.standardError = err
        do {
            try task.run()
        } catch {
            return Result(status: -1, stdout: "", stderr: error.localizedDescription)
        }
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            task.waitUntilExit()
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            task.terminate()
            _ = done.wait(timeout: .now() + 2)
            return Result(status: -2, stdout: "", stderr: "pmset timed out")
        }
        let stdout = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let stderr = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return Result(status: task.terminationStatus, stdout: stdout, stderr: stderr)
    }
}

/// Who holds "disable sleep", tracked per XPC connection (§5.3, C7, D2).
///
/// - `pmset disablesleep 1` is applied while at least one connection holds it and reverted
///   the moment the last holder disconnects, which includes the app crashing: XPC
///   invalidation reaches the helper within milliseconds.
/// - Before applying it the helper writes a root-owned marker. When the helper starts
///   there are no holders yet, so a marker left by a reboot or a helper crash is reverted.
/// - A disablesleep the helper did not apply (the user's own, or an older Rig's) is never
///   touched here; Settings offers to undo the latter (§13).
final class SleepHoldRegistry: @unchecked Sendable {
    private struct Marker: Codable {
        var sleepDisabledByHelper: Bool
        var since: Date
    }

    private let queue = DispatchQueue(label: "ai.minocorp.rig.core.system-helper", qos: .utility)
    private let markerURL = URL(fileURLWithPath: "/Library/Application Support/Rig/helper-state.json")
    private var holders: Set<UInt64> = []
    private var applied = false

    func reconcileOnStart() {
        queue.sync {
            guard let data = try? Data(contentsOf: markerURL),
                  let marker = try? JSONDecoder.marker.decode(Marker.self, from: data),
                  marker.sleepDisabledByHelper else {
                return
            }
            log.info("found a disablesleep marker from \(marker.since, privacy: .public) with no holder; reverting")
            revertLocked()
        }
    }

    func set(_ hold: Bool, holder: UInt64, reply: @escaping @Sendable (Bool, String?) -> Void) {
        queue.async { [self] in
            if hold {
                holders.insert(holder)
                if applied {
                    reply(true, nil)
                    return
                }
                guard writeMarker() else {
                    holders.remove(holder)
                    reply(false, "Could not record the helper state.")
                    return
                }
                let result = PMSet.run(["-a", "disablesleep", "1"])
                if result.succeeded {
                    applied = true
                    log.info("disablesleep 1 for \(self.holders.count) holder(s)")
                    reply(true, nil)
                } else {
                    holders.remove(holder)
                    removeMarker()
                    reply(false, Self.message(for: result))
                }
            } else {
                holders.remove(holder)
                if holders.isEmpty, applied {
                    let ok = revertLocked()
                    reply(ok, ok ? nil : "pmset could not restore sleep")
                } else {
                    reply(true, nil)
                }
            }
        }
    }

    func connectionClosed(_ holder: UInt64) {
        queue.async { [self] in
            guard holders.remove(holder) != nil else { return }
            log.info("holder \(holder) disconnected; \(self.holders.count) left")
            if holders.isEmpty, applied {
                revertLocked()
            }
        }
    }

    func isSleepDisabled(reply: @escaping @Sendable (Bool) -> Void) {
        queue.async {
            let result = PMSet.run(["-g"])
            let disabled = result.stdout.components(separatedBy: .newlines).contains { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                return trimmed.hasPrefix("SleepDisabled") && trimmed.hasSuffix("1")
            }
            reply(disabled)
        }
    }

    @discardableResult
    private func revertLocked() -> Bool {
        let result = PMSet.run(["-a", "disablesleep", "0"])
        guard result.succeeded else {
            // Keep the marker so the next start tries again.
            log.error("pmset disablesleep 0 failed: \(Self.message(for: result), privacy: .public)")
            return false
        }
        applied = false
        removeMarker()
        log.info("disablesleep 0")
        return true
    }

    private func writeMarker() -> Bool {
        do {
            let fm = FileManager.default
            try fm.createDirectory(
                at: markerURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o755]
            )
            let data = try JSONEncoder.marker.encode(Marker(sleepDisabledByHelper: true, since: Date()))
            try data.write(to: markerURL, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: markerURL.path)
            return true
        } catch {
            log.error("could not write the helper marker: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func removeMarker() {
        try? FileManager.default.removeItem(at: markerURL)
    }

    private static func message(for result: PMSet.Result) -> String {
        let text = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "pmset exited with status \(result.status)" : text
    }
}

extension JSONEncoder {
    static var marker: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

extension JSONDecoder {
    static var marker: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// One exported object per connection, so every call knows which connection holds what.
final class SystemHelperService: NSObject, RigSystemHelperProtocol, @unchecked Sendable {
    private let holder: UInt64
    private let registry: SleepHoldRegistry

    init(holder: UInt64, registry: SleepHoldRegistry) {
        self.holder = holder
        self.registry = registry
    }

    func ping(reply: @escaping @Sendable (Bool, String) -> Void) {
        reply(true, "RigSystemHelper 2.1")
    }

    /// true holds "disable sleep" for this connection; false releases this connection's hold.
    func setClamshellSleepDisabled(_ disabled: Bool, reply: @escaping @Sendable (Bool, String?) -> Void) {
        registry.set(disabled, holder: holder, reply: reply)
    }

    func getClamshellSleepDisabled(reply: @escaping @Sendable (Bool) -> Void) {
        registry.isSleepDisabled(reply: reply)
    }
}

final class SystemHelperDelegate: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    /// Checked by the system against the connecting process's audit token, not its pid (D6).
    static let clientRequirement = "identifier \"\(RigXPCServiceName.appBundleID)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(RigXPCServiceName.teamID)\""

    private let registry: SleepHoldRegistry
    private let lock = NSLock()
    private var nextHolder: UInt64 = 0

    init(registry: SleepHoldRegistry) {
        self.registry = registry
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        newConnection.setCodeSigningRequirement(Self.clientRequirement)
        let holder = lock.withLock { () -> UInt64 in
            nextHolder += 1
            return nextHolder
        }
        let registry = registry
        newConnection.exportedInterface = NSXPCInterface(with: RigSystemHelperProtocol.self)
        newConnection.exportedObject = SystemHelperService(holder: holder, registry: registry)
        newConnection.invalidationHandler = { registry.connectionClosed(holder) }
        newConnection.interruptionHandler = { registry.connectionClosed(holder) }
        newConnection.resume()
        return true
    }
}

let registry = SleepHoldRegistry()
registry.reconcileOnStart()
let delegate = SystemHelperDelegate(registry: registry)
let listener = NSXPCListener(machServiceName: RigXPCServiceName.systemHelper)
listener.delegate = delegate
listener.resume()
RunLoop.main.run()
