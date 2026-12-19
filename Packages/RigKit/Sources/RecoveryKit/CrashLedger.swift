import Foundation

/// How the app ended when it did not say goodbye (§2.2).
public enum ExitKind: String, Codable, Sendable, Equatable {
    /// A crash report with the app's pid appeared.
    case crash
    /// A JetsamEvent report names the pid (memory pressure).
    case jetsam
    /// No report: `kill -9`, Force Quit or Activity Monitor. Not relaunched.
    case killed
}

/// One unclean exit in `runtime/crash-ledger.json` (§2.4).
public struct CrashRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var time: Date
    public var build: String
    public var kind: ExitKind
    /// A module ID, `core` or `unknown`.
    public var module: String
    public var confidence: AttributionConfidence
    public var evidence: AttributionEvidence?
    public var exceptionType: String?
    public var signal: String?
    public var queue: String?
    public var uptimeSec: Double?
    public var pid: Int32?
    /// File name of the report's copy in `runtime/diagnostics/`.
    public var report: String?

    public init(
        id: String = UUID().uuidString,
        time: Date,
        build: String,
        kind: ExitKind,
        module: String,
        confidence: AttributionConfidence,
        evidence: AttributionEvidence? = nil,
        exceptionType: String? = nil,
        signal: String? = nil,
        queue: String? = nil,
        uptimeSec: Double? = nil,
        pid: Int32? = nil,
        report: String? = nil
    ) {
        self.id = id
        self.time = time
        self.build = build
        self.kind = kind
        self.module = module
        self.confidence = confidence
        self.evidence = evidence
        self.exceptionType = exceptionType
        self.signal = signal
        self.queue = queue
        self.uptimeSec = uptimeSec
        self.pid = pid
        self.report = report
    }

    /// The record for a crash with a report.
    public static func crash(
        report: CrashReport,
        attribution: CrashAttributionResult,
        exitedAt: Date,
        fallbackBuild: String,
        pid: Int32,
        reportFile: String?
    ) -> CrashRecord {
        CrashRecord(
            time: exitedAt,
            build: report.build ?? fallbackBuild,
            kind: .crash,
            module: attribution.module,
            confidence: attribution.confidence,
            evidence: attribution.evidence,
            exceptionType: report.exceptionType,
            signal: report.signal,
            queue: attribution.queue,
            uptimeSec: report.processUptime,
            pid: pid,
            report: reportFile
        )
    }

    /// The record for an exit without a crash report.
    public static func withoutReport(kind: ExitKind, exitedAt: Date, build: String, pid: Int32, uptimeSec: Double?) -> CrashRecord {
        CrashRecord(
            time: exitedAt,
            build: build,
            kind: kind,
            module: CrashCulprit.unknown,
            confidence: .low,
            evidence: AttributionEvidence.none,
            uptimeSec: uptimeSec,
            pid: pid
        )
    }
}

/// A module kept off for the rest of a build (§2.4).
public struct QuarantineEntry: Codable, Sendable, Equatable {
    public var module: String
    public var build: String
    public var since: Date
    public var crashCount: Int
    public var lastCrashAt: Date
    public var lastCrashID: String

    public init(module: String, build: String, since: Date, crashCount: Int, lastCrashAt: Date, lastCrashID: String) {
        self.module = module
        self.build = build
        self.since = since
        self.crashCount = crashCount
        self.lastCrashAt = lastCrashAt
        self.lastCrashID = lastCrashID
    }
}

public struct SafeModeEntry: Codable, Sendable, Equatable {
    public enum Reason: String, Codable, Sendable, Equatable {
        /// `core` or `unknown` crashed 3 times in 10 minutes.
        case repeatedCoreCrashes
        /// 5 unclean exits in 10 minutes; relaunching stopped.
        case relaunchStopped
    }

    public var since: Date
    public var reason: Reason
    public var crashIDs: [String]

    public init(since: Date, reason: Reason, crashIDs: [String]) {
        self.since = since
        self.reason = reason
        self.crashIDs = crashIDs
    }
}

/// The last relaunch the supervisor did, for the banner.
public struct RecoveryNote: Codable, Sendable, Equatable {
    public var crashID: String
    public var module: String
    public var confidence: AttributionConfidence
    public var exitedAt: Date
    public var relaunchedAt: Date

    public init(crashID: String, module: String, confidence: AttributionConfidence, exitedAt: Date, relaunchedAt: Date) {
        self.crashID = crashID
        self.module = module
        self.confidence = confidence
        self.exitedAt = exitedAt
        self.relaunchedAt = relaunchedAt
    }
}

/// `runtime/crash-ledger.json`. The supervisor writes it; the app reads it, and writes it
/// only while the supervisor is off (§2.1).
public struct CrashLedger: Codable, Sendable, Equatable {
    public static let maxRecords = 50

    public var version = 1
    /// Oldest first, at most `maxRecords`.
    public var records: [CrashRecord] = []
    public var quarantine: [String: QuarantineEntry] = [:]
    public var safeMode: SafeModeEntry?
    public var lastRecovery: RecoveryNote?
    /// When the user turned a quarantined module back on; earlier crashes no longer count.
    public var quarantineClearedAt: [String: Date] = [:]
    /// When the user left safe mode; earlier exits no longer count toward safe mode or the
    /// relaunch stop.
    public var safeModeClearedAt: Date?

    public init() {}

    enum CodingKeys: String, CodingKey {
        case version, records, quarantine, safeMode, lastRecovery, quarantineClearedAt, safeModeClearedAt
    }

    /// Lenient: a missing or unreadable field takes its default, so one bad value does not
    /// throw the whole ledger away.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        records = (try? c.decodeIfPresent([CrashRecord].self, forKey: .records)) ?? []
        quarantine = (try? c.decodeIfPresent([String: QuarantineEntry].self, forKey: .quarantine)) ?? [:]
        safeMode = try? c.decodeIfPresent(SafeModeEntry.self, forKey: .safeMode)
        lastRecovery = try? c.decodeIfPresent(RecoveryNote.self, forKey: .lastRecovery)
        quarantineClearedAt = (try? c.decodeIfPresent([String: Date].self, forKey: .quarantineClearedAt)) ?? [:]
        safeModeClearedAt = try? c.decodeIfPresent(Date.self, forKey: .safeModeClearedAt)
    }

    public mutating func append(_ record: CrashRecord) {
        records.append(record)
        if records.count > Self.maxRecords {
            records.removeFirst(records.count - Self.maxRecords)
        }
    }

    public func record(id: String) -> CrashRecord? {
        records.last { $0.id == id }
    }
}

/// The supervisor's handle on `runtime/crash-ledger.json`. A ledger that could not be
/// written is kept in memory and served to later loads, so the relaunch stop and the
/// quarantine and safe mode counts keep every exit even while the file cannot be written
/// (a runtime folder that is not writable, a corrupt file that cannot be moved aside).
/// Otherwise each crash would be judged as the first and relaunched after 2 s forever.
public final class CrashLedgerFile {
    public let url: URL
    private var unsaved: CrashLedger?

    public init(url: URL) {
        self.url = url
    }

    public func load() -> CrashLedger {
        unsaved ?? CrashLedgerStore.load(url)
    }

    public func save(_ ledger: CrashLedger) throws {
        do {
            try CrashLedgerStore.save(ledger, to: url)
            unsaved = nil
        } catch {
            unsaved = ledger
            throw error
        }
    }

    /// A ledger is held only in memory because the file could not be written.
    public var hasUnsavedLedger: Bool { unsaved != nil }

    /// Tries again to write a ledger held in memory. True when nothing is left unsaved.
    /// The supervisor must not exit while this is false: the next one would read the old
    /// file and forget the exits that count toward the relaunch stop and safe mode.
    @discardableResult
    public func flush() -> Bool {
        guard let unsaved else { return true }
        return (try? save(unsaved)) != nil
    }
}

public enum CrashLedgerStore {
    /// An empty ledger when the file is missing. An unreadable file is kept as
    /// `crash-ledger.corrupt-<time>.json` and an empty ledger is returned.
    public static func load(_ url: URL) -> CrashLedger {
        guard let data = try? Data(contentsOf: url) else { return CrashLedger() }
        if let ledger = try? decoder.decode(CrashLedger.self, from: data) {
            return ledger
        }
        let backup = url.deletingLastPathComponent()
            .appendingPathComponent("crash-ledger.corrupt-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: url, to: backup)
        return CrashLedger()
    }

    public static func save(_ ledger: CrashLedger, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(ledger).write(to: url, options: .atomic)
    }

    public static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    public static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
