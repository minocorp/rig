import Foundation
import RigIPC
import PlatformCBridge

/// Opt-in privileged helper daemon (`SMAppService.daemon`).
/// Strictly allowlisted operations: closed-display (clamshell) sleep override only.
final class SystemHelperService: NSObject, RigSystemHelperProtocol, @unchecked Sendable {
    private let queue = DispatchQueue(label: "ai.minocorp.rig.system-helper", qos: .utility)

    func ping(reply: @escaping @Sendable (Bool, String) -> Void) {
        reply(true, "RigSystemHelper 2.0")
    }

    func setClamshellSleepDisabled(_ disabled: Bool, reply: @escaping @Sendable (Bool, String?) -> Void) {
        queue.async {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            task.arguments = ["-a", "disablesleep", disabled ? "1" : "0"]
            let stderrPipe = Pipe()
            task.standardError = stderrPipe
            do {
                try task.run()
                task.waitUntilExit()
                if task.terminationStatus == 0 {
                    reply(true, nil)
                } else {
                    let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    let errStr = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    reply(false, errStr?.isEmpty == false ? errStr : "pmset exited with status \(task.terminationStatus)")
                }
            } catch {
                reply(false, error.localizedDescription)
            }
        }
    }

    func getClamshellSleepDisabled(reply: @escaping @Sendable (Bool) -> Void) {
        queue.async {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            task.arguments = ["-g"]
            let stdoutPipe = Pipe()
            task.standardOutput = stdoutPipe
            do {
                try task.run()
                task.waitUntilExit()
                let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                let output = String(data: data, encoding: .utf8) ?? ""
                let disabled = output.components(separatedBy: .newlines).contains { line in
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    return trimmed.hasPrefix("SleepDisabled") && trimmed.hasSuffix("1")
                }
                reply(disabled)
            } catch {
                reply(false)
            }
        }
    }
}

final class SystemHelperDelegate: NSObject, NSXPCListenerDelegate {
    private let service = SystemHelperService()

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        let verified = RigVerifyXPCConnection(
            newConnection,
            RigXPCServiceName.teamID,
            RigXPCServiceName.appBundleID
        )
        guard verified else {
            return false
        }
        newConnection.exportedInterface = NSXPCInterface(with: RigSystemHelperProtocol.self)
        newConnection.exportedObject = service
        newConnection.resume()
        return true
    }
}

let delegate = SystemHelperDelegate()
let listener = NSXPCListener(machServiceName: RigXPCServiceName.systemHelper)
listener.delegate = delegate
listener.resume()
RunLoop.main.run()
