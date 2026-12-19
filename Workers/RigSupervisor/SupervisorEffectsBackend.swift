import CoreFoundation
import Foundation
import PlatformCBridge
import RecoveryKit

/// Reads and writes the user-level effects the supervisor reverts after an unclean exit
/// (§5.2): the hidutil key mapping and the pointer settings. Same calls as the app's
/// `LiveSystemEffectsBackend`, without CoreKit.
struct SupervisorEffectsBackend: SystemEffectsBackend {
    private static let hidutil = "/usr/bin/hidutil"
    private static var linearKey: CFString { "com.apple.mouse.linear" as CFString }

    func readHIDMapping() -> [HIDKeyMapping]? {
        guard let result = ToolRun.run(Self.hidutil, ["property", "--get", "UserKeyMapping"]), result.status == 0 else {
            return nil
        }
        return HIDUtilText.parseEffectiveMapping(result.output)
    }

    func writeHIDMapping(_ mapping: [HIDKeyMapping]) -> Bool {
        let argument = HIDUtilText.setArgument(for: mapping)
        return ToolRun.run(Self.hidutil, ["property", "--set", argument])?.status == 0
    }

    func readPointer() -> PointerSettings? {
        let raw = CFPreferencesCopyAppValue(Self.linearKey, kCFPreferencesAnyApplication)
        let linear = raw.flatMap { $0 as? Bool }
        var scaling = 0.0
        return PointerSettings(linear: linear, scaling: RigGetMouseScaling(&scaling) ? scaling : nil)
    }

    func applyLinearPointer() -> Bool {
        RigSetPointerLinear(true)
    }

    func restorePointer(_ original: PointerSettings) -> Bool {
        let value: CFPropertyList? = original.linear.map { $0 ? kCFBooleanTrue : kCFBooleanFalse }
        CFPreferencesSetAppValue(Self.linearKey, value, kCFPreferencesAnyApplication)
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        if let scaling = original.scaling, scaling >= 0 {
            return RigSetMouseScaling(scaling)
        }
        return true
    }
}

/// Runs a tool with a hard timeout. Blocks the caller.
enum ToolRun {
    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()

        func set(_ value: Data) { lock.withLock { data = value } }
        func get() -> Data { lock.withLock { data } }
    }

    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval = 3) -> (status: Int32, output: String)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }
        let output = Output()
        let read = DispatchSemaphore(value: 0)
        DispatchQueue(label: "ai.minocorp.rig.core.supervisor.tool").async {
            output.set(pipe.fileHandleForReading.readDataToEndOfFile())
            read.signal()
        }
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = exited.wait(timeout: .now() + 2)
            return nil
        }
        _ = read.wait(timeout: .now() + 1)
        return (process.terminationStatus, String(decoding: output.get(), as: UTF8.self))
    }
}
