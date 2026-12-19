import Foundation

/// Finds the report ReportCrash writes for a pid (§2.2, §16-3). Reports land in
/// `~/Library/Logs/DiagnosticReports/<name>-<date>.ips`, usually within 0.2–1 s and up to
/// about 10 s for the first crash after boot, and later move to `Retired/`.
public struct CrashReportLocator: Sendable {
    public var directories: [URL]
    /// Where JetsamEvent reports are looked for. The system writes them to
    /// `/Library/Logs/DiagnosticReports`, not the user's folder (§16-7).
    public var jetsamDirectories: [URL]
    public var processName: String

    /// `jetsamDirectories` defaults to `directories`.
    public init(directories: [URL], processName: String = "Rig", jetsamDirectories: [URL]? = nil) {
        self.directories = directories
        self.processName = processName
        self.jetsamDirectories = jetsamDirectories ?? directories
    }

    public static func standard(processName: String = "Rig") -> CrashReportLocator {
        let reports = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
        let system = URL(fileURLWithPath: "/Library/Logs/DiagnosticReports", isDirectory: true)
        return CrashReportLocator(
            directories: [reports, reports.appendingPathComponent("Retired", isDirectory: true)],
            processName: processName,
            jetsamDirectories: [system, reports]
        )
    }

    /// The crash report whose top-level `pid` is `pid`, among files changed at or after
    /// `notBefore` (minus a little slack for clock rounding).
    public func findCrashReport(pid: Int32, notBefore: Date) -> (url: URL, report: CrashReport)? {
        for url in candidates(prefix: "\(processName)-", in: directories, notBefore: notBefore) {
            guard let data = try? Data(contentsOf: url),
                  let report = CrashReportParser.parse(data),
                  report.pid == pid else {
                continue
            }
            return (url, report)
        }
        return nil
    }

    /// A JetsamEvent report that killed `pid`. Best effort: those files are readable only
    /// by root and `_analyticsusers` (admin accounts are members) (§16-7).
    public func findJetsamEvent(pid: Int32, notBefore: Date) -> URL? {
        for url in candidates(prefix: "JetsamEvent-", in: jetsamDirectories, notBefore: notBefore) {
            guard let data = try? Data(contentsOf: url) else { continue }
            if CrashReportParser.jetsamEventMentions(pid: pid, in: data) {
                return url
            }
        }
        return nil
    }

    private func candidates(prefix: String, in directories: [URL], notBefore: Date) -> [URL] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .creationDateKey]
        let cutoff = notBefore.addingTimeInterval(-2)
        var found: [(URL, Date)] = []
        for directory in directories {
            guard let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
                continue
            }
            for url in items where url.lastPathComponent.hasPrefix(prefix) && url.pathExtension == "ips" {
                let values = try? url.resourceValues(forKeys: Set(keys))
                let date = values?.contentModificationDate ?? values?.creationDate ?? .distantPast
                if date >= cutoff {
                    found.append((url, date))
                }
            }
        }
        return found.sorted { $0.1 > $1.1 }.map(\.0)
    }
}

/// Copies of recent reports in `runtime/diagnostics/` (§2.4: the last 20).
public enum DiagnosticsArchive {
    public static let keptReports = 20

    /// Copies `report` into `directory` and deletes the oldest copies past `keep`.
    /// Returns the copy's file name.
    @discardableResult
    public static func store(report: URL, in directory: URL, keep: Int = keptReports) -> String? {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let destination = directory.appendingPathComponent(report.lastPathComponent)
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.copyItem(at: report, to: destination)
        } catch {
            return nil
        }
        prune(directory, keep: keep)
        return report.lastPathComponent
    }

    public static func prune(_ directory: URL, keep: Int) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let reports = items
            .filter { $0.pathExtension == "ips" }
            .map { url -> (URL, Date) in
                let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                return (url, date)
            }
            .sorted { $0.1 > $1.1 }
        guard reports.count > keep else { return }
        for (url, _) in reports[keep...] {
            try? fm.removeItem(at: url)
        }
    }
}
