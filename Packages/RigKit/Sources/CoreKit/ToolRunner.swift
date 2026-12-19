import Foundation
import Synchronization

/// Result of running an external tool.
public struct ToolResult: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data
    public let timedOut: Bool

    public init(exitCode: Int32, stdout: Data, stderr: Data, timedOut: Bool) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
    }

    public var stdoutString: String { String(decoding: stdout, as: UTF8.self) }
    public var stderrString: String { String(decoding: stderr, as: UTF8.self) }
    public var succeeded: Bool { exitCode == 0 && !timedOut }
}

public enum ToolError: Error, Sendable, Equatable {
    case launchFailed(String)
}

/// Runs external processes with a hard timeout: past it the process gets SIGTERM, then
/// SIGKILL two seconds later. Never call the blocking form on the main thread.
public enum ToolRunner {
    private final class Box<T: Sendable>: Sendable {
        let value: Mutex<T>
        init(_ value: T) { self.value = Mutex(value) }
    }

    private final class ProcessRef: @unchecked Sendable {
        let process: Process
        init(_ process: Process) { self.process = process }
    }

    /// Runs the tool and blocks the calling thread until it exits or is killed.
    public static func runBlocking(_ tool: URL, _ arguments: [String], timeout: Duration) throws -> ToolResult {
        #if DEBUG
        dispatchPrecondition(condition: .notOnQueue(.main))
        #endif
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw ToolError.launchFailed(error.localizedDescription)
        }
        let ref = ProcessRef(process)
        let timedOut = Box(false)
        let errData = Box(Data())
        let readers = DispatchGroup()
        let ioQueue = DispatchQueue(label: RigQueueLabel.core("tool-io"), attributes: .concurrent)
        readers.enter()
        ioQueue.async {
            let data = err.fileHandleForReading.readDataToEndOfFile()
            errData.value.withLock { $0 = data }
            readers.leave()
        }
        let killer = DispatchWorkItem {
            guard ref.process.isRunning else { return }
            timedOut.value.withLock { $0 = true }
            ref.process.terminate()
            ioQueue.asyncAfter(deadline: .now() + 2) {
                if ref.process.isRunning {
                    kill(ref.process.processIdentifier, SIGKILL)
                }
            }
        }
        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        ioQueue.asyncAfter(deadline: .now() + seconds, execute: killer)
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        killer.cancel()
        readers.wait()
        return ToolResult(
            exitCode: process.terminationStatus,
            stdout: outData,
            stderr: errData.value.withLock { $0 },
            timedOut: timedOut.value.withLock { $0 }
        )
    }

    /// Runs the tool on `queue` without blocking the caller.
    public static func run(
        _ tool: URL,
        _ arguments: [String],
        timeout: Duration,
        on queue: DispatchQueue
    ) async throws -> ToolResult {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ToolResult, any Error>) in
            queue.async {
                continuation.resume(with: Result { try runBlocking(tool, arguments, timeout: timeout) })
            }
        }
    }
}
