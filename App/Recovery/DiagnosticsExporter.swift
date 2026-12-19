import AppKit
import Foundation
import OSLog
import CoreKit

/// Settings > Recovery > Export Diagnostics (§10.2): a zip a user can attach to an issue.
/// It holds the crash ledger, the copied crash reports and other files in
/// `runtime/diagnostics/`, the effects journal, the supervisor policy, this process's log
/// entries (`OSLogStore`, current process) and the module states.
enum DiagnosticsExporter {
    struct ModuleStateRecord: Codable, Sendable {
        var id: String
        var name: String
        var enabled: Bool
        var state: String
    }

    enum ExportError: LocalizedError {
        case zipFailed(String)

        var errorDescription: String? {
            switch self {
            case .zipFailed(let message): return message
            }
        }
    }

    static func defaultFileName(now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "Rig-Diagnostics-\(formatter.string(from: now)).zip"
    }

    @MainActor
    static func moduleStates(of host: ModuleHost) -> [ModuleStateRecord] {
        host.modules.map { module in
            ModuleStateRecord(
                id: module.id,
                name: module.name,
                enabled: host.configStore.isModuleEnabled(module.id),
                state: String(describing: host.state(for: module.id))
            )
        }
    }

    /// Gathers everything into a temporary folder and zips it with `ditto`, off the main thread.
    @concurrent
    static func export(to destination: URL, moduleStates: [ModuleStateRecord], paths: RigPaths = .standard) async throws {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("Rig-Diagnostics-\(UUID().uuidString)", isDirectory: true)
        let folder = staging.appendingPathComponent(destination.deletingPathExtension().lastPathComponent, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        for file in [paths.crashLedger, paths.effectsJournal, paths.supervisorPolicy] where fm.fileExists(atPath: file.path) {
            try? fm.copyItem(at: file, to: folder.appendingPathComponent(file.lastPathComponent))
        }
        if fm.fileExists(atPath: paths.diagnostics.path) {
            try? fm.copyItem(at: paths.diagnostics, to: folder.appendingPathComponent("diagnostics", isDirectory: true))
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(moduleStates).write(to: folder.appendingPathComponent("module-states.json"))
        try Data(systemSummary().utf8).write(to: folder.appendingPathComponent("system.txt"))
        try Data(logEntries().utf8).write(to: folder.appendingPathComponent("log.txt"))

        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        let result = try ToolRunner.runBlocking(
            URL(fileURLWithPath: "/usr/bin/ditto"),
            ["-c", "-k", "--keepParent", folder.path, destination.path],
            timeout: .seconds(60)
        )
        guard result.succeeded else {
            throw ExportError.zipFailed(result.stderrString.isEmpty ? "ditto exited with \(result.exitCode)" : result.stderrString)
        }
    }

    private static func systemSummary() -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return """
        Rig \(version) (\(build))
        \(ProcessInfo.processInfo.operatingSystemVersionString)
        Exported \(Date().formatted(.iso8601))

        """
    }

    /// Rig's own log entries from this process. Private values stay redacted.
    private static func logEntries() -> String {
        do {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let entries = try store.getEntries()
            var lines: [String] = []
            for case let entry as OSLogEntryLog in entries where entry.subsystem.hasPrefix(RigLog.subsystem) {
                lines.append("\(entry.date.formatted(.iso8601)) [\(entry.category)] \(level(entry.level)) \(entry.composedMessage)")
            }
            if lines.count > 5000 {
                lines = Array(lines.suffix(5000))
            }
            return lines.joined(separator: "\n") + "\n"
        } catch {
            return "Could not read the log: \(error.localizedDescription)\n"
        }
    }

    private static func level(_ level: OSLogEntryLog.Level) -> String {
        switch level {
        case .debug: return "debug"
        case .info: return "info"
        case .notice: return "notice"
        case .error: return "error"
        case .fault: return "fault"
        default: return "-"
        }
    }
}
