import Foundation

/// A crash report (`.ips`), as far as recovery needs it (§2.3).
///
/// The file is one JSON header line followed by the body JSON. Every field is optional:
/// the parser never traps, and a report it cannot read gives nil, which attribution turns
/// into `unknown` (§2.5).
public struct CrashReport: Sendable, Equatable {
    public struct Frame: Sendable, Equatable {
        public var imageIndex: Int?
        public var imageOffset: UInt64?

        public init(imageIndex: Int?, imageOffset: UInt64?) {
            self.imageIndex = imageIndex
            self.imageOffset = imageOffset
        }
    }

    public struct Thread: Sendable, Equatable {
        public var triggered: Bool
        public var queue: String?
        public var name: String?
        public var frames: [Frame]

        public init(triggered: Bool = false, queue: String? = nil, name: String? = nil, frames: [Frame] = []) {
            self.triggered = triggered
            self.queue = queue
            self.name = name
            self.frames = frames
        }

        /// The dispatch queue label, or else the thread name.
        public var label: String? { queue ?? name }
    }

    public struct Image: Sendable, Equatable {
        /// Lowercase hex without dashes (`CrashReportParser.normalizeUUID`).
        public var uuid: String?
        public var name: String?
        public var bundleID: String?
        public var base: UInt64?

        public init(uuid: String?, name: String? = nil, bundleID: String? = nil, base: UInt64? = nil) {
            self.uuid = uuid
            self.name = name
            self.bundleID = bundleID
            self.base = base
        }
    }

    public var bugType: String?
    public var incidentID: String?
    public var pid: Int32?
    public var procName: String?
    public var bundleID: String?
    public var appVersion: String?
    /// CFBundleVersion of the crashed app (header `build_version`).
    public var build: String?
    /// The main executable's UUID (header `slice_uuid`), normalized.
    public var sliceUUID: String?
    public var exceptionType: String?
    public var signal: String?
    public var faultingThread: Int?
    public var threads: [Thread] = []
    public var images: [Image] = []
    /// Present for uncaught Objective-C exceptions. For an exception AppKit catches and
    /// crashes on (`NSApplicationCrashOnExceptions`), read from the text `asiBacktraces`.
    public var lastExceptionBacktrace: [Frame] = []
    public var procLaunch: Date?
    public var captureTime: Date?

    public init() {}

    /// The crashed thread: `faultingThread` when it is a valid index, else the one marked
    /// `triggered`.
    public var crashedThread: Thread? {
        if let index = faultingThread, threads.indices.contains(index) {
            return threads[index]
        }
        return threads.first { $0.triggered }
    }

    /// How long the process ran, when both times could be read.
    public var processUptime: TimeInterval? {
        guard let procLaunch, let captureTime else { return nil }
        let uptime = captureTime.timeIntervalSince(procLaunch)
        return uptime >= 0 ? uptime : nil
    }
}

public enum CrashReportParser {
    /// Parses an `.ips` file. Nil when the body is not a JSON object.
    public static func parse(_ data: Data) -> CrashReport? {
        guard let split = splitHeader(data) else { return nil }
        guard let body = jsonObject(split.body) else { return nil }
        let header = split.header.flatMap(jsonObject) ?? [:]

        var report = CrashReport()
        report.bugType = string(header["bug_type"]) ?? string(body["bug_type"])
        report.incidentID = string(header["incident_id"]) ?? string(body["incident"])
        report.pid = int32(body["pid"])
        report.procName = string(body["procName"]) ?? string(header["name"])
        report.bundleID = string(header["bundleID"])
        report.appVersion = string(header["app_version"])
        report.build = string(header["build_version"])
        report.sliceUUID = string(header["slice_uuid"]).map(normalizeUUID)

        if let exception = body["exception"] as? [String: Any] {
            report.exceptionType = string(exception["type"])
            report.signal = string(exception["signal"])
        }
        report.faultingThread = int(body["faultingThread"])
        report.threads = (body["threads"] as? [Any] ?? []).compactMap { item in
            guard let thread = item as? [String: Any] else { return nil }
            return CrashReport.Thread(
                triggered: (thread["triggered"] as? Bool) ?? false,
                queue: string(thread["queue"]),
                name: string(thread["name"]),
                frames: frames(thread["frames"])
            )
        }
        report.images = (body["usedImages"] as? [Any] ?? []).map { item in
            guard let image = item as? [String: Any] else { return CrashReport.Image(uuid: nil) }
            return CrashReport.Image(
                uuid: string(image["uuid"]).map(normalizeUUID),
                name: string(image["name"]),
                bundleID: string(image["CFBundleIdentifier"]),
                base: uint64(image["base"])
            )
        }
        report.lastExceptionBacktrace = frames(body["lastExceptionBacktrace"])
        if report.lastExceptionBacktrace.isEmpty {
            // With NSApplicationCrashOnExceptions, -[NSApplication run] catches the exception
            // and +[NSApplication _crashOnException:] traps after the stack has unwound. The
            // exception's own stack is then only in `asiBacktraces`, as text [VM 27.2].
            report.lastExceptionBacktrace = textFrames(body["asiBacktraces"], images: report.images)
        }
        report.procLaunch = string(body["procLaunch"]).flatMap(parseDate)
        report.captureTime = string(body["captureTime"]).flatMap(parseDate)
        return report
    }

    /// Whether a JetsamEvent report says jetsam killed `pid`. The report lists every
    /// process that was running (about a thousand), each with its pid; only the ones it
    /// killed carry a `reason` (`per-process-limit`, `vm-pageshortage`, ...). A pid
    /// that is merely listed was alive then, so a later `kill -9` must not count as jetsam.
    public static func jetsamEventMentions(pid: Int32, in data: Data) -> Bool {
        guard let split = splitHeader(data), let body = jsonObject(split.body) else { return false }
        let processes = body["processes"] as? [Any] ?? []
        return processes.contains { item in
            guard let process = item as? [String: Any], int32(process["pid"]) == pid,
                  let reason = string(process["reason"]) else { return false }
            return !reason.isEmpty
        }
    }

    /// Lowercase hex digits only, so `dwarfdump`'s uppercase form and the report's
    /// lowercase dashed form compare equal.
    public static func normalizeUUID(_ uuid: String) -> String {
        String(uuid.lowercased().filter { $0.isHexDigit })
    }

    // MARK: Helpers

    private static func splitHeader(_ data: Data) -> (header: Data?, body: Data)? {
        guard !data.isEmpty else { return nil }
        guard let newline = data.firstIndex(of: 0x0A) else {
            return (nil, data)
        }
        let header = data[data.startIndex..<newline]
        let body = data[data.index(after: newline)...]
        // Some writers put the whole report in one object; then the "header" is the body.
        if body.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) {
            return (nil, Data(header))
        }
        return (Data(header), Data(body))
    }

    private static func jsonObject(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) as? [String: Any]
    }

    /// Frames of text backtraces such as `asiBacktraces`, one per line:
    /// `3   Rig    0x0000000104f7228c symbol + 68`. Each address is resolved against the
    /// image of that name with the nearest base below it; lines that do not resolve are
    /// skipped.
    static func textFrames(_ value: Any?, images: [CrashReport.Image]) -> [CrashReport.Frame] {
        var result: [CrashReport.Frame] = []
        for case let text as String in value as? [Any] ?? [] {
            for line in text.split(whereSeparator: \.isNewline) {
                let fields = line.split(separator: " ", omittingEmptySubsequences: true)
                guard fields.count >= 3, fields[0].allSatisfy(\.isNumber),
                      let at = fields.indices.dropFirst(2).first(where: { fields[$0].hasPrefix("0x") }),
                      let address = UInt64(fields[at].dropFirst(2), radix: 16) else {
                    continue
                }
                let name = fields[1..<at].joined(separator: " ")
                let match = images.indices
                    .compactMap { index -> (index: Int, base: UInt64)? in
                        guard images[index].name == name, let base = images[index].base, base <= address else { return nil }
                        return (index, base)
                    }
                    .max { $0.base < $1.base }
                guard let match else { continue }
                result.append(CrashReport.Frame(imageIndex: match.index, imageOffset: address - match.base))
            }
        }
        return result
    }

    private static func frames(_ value: Any?) -> [CrashReport.Frame] {
        (value as? [Any] ?? []).compactMap { item in
            guard let frame = item as? [String: Any] else { return nil }
            return CrashReport.Frame(imageIndex: int(frame["imageIndex"]), imageOffset: uint64(frame["imageOffset"]))
        }
    }

    static func string(_ value: Any?) -> String? {
        switch value {
        case let string as String:
            return string
        case let number as NSNumber:
            return number.stringValue
        default:
            return nil
        }
    }

    static func int(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber else { return nil }
        return Int(exactly: number.doubleValue)
    }

    static func int32(_ value: Any?) -> Int32? {
        guard let number = value as? NSNumber else { return nil }
        return Int32(exactly: number.doubleValue)
    }

    static func uint64(_ value: Any?) -> UInt64? {
        guard let number = value as? NSNumber else { return nil }
        let double = number.doubleValue
        guard double >= 0, double.isFinite else { return nil }
        // Offsets and bases fit in 53 bits; stay exact past that through the unsigned value.
        return double < 9_007_199_254_740_992 ? UInt64(exactly: double.rounded(.towardZero)) : number.uint64Value
    }

    /// `2026-12-17 15:26:33.1745 +0900`
    static func parseDate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd HH:mm:ss.SSSS Z", "yyyy-MM-dd HH:mm:ss.SS Z", "yyyy-MM-dd HH:mm:ss Z"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) {
                return date
            }
        }
        return nil
    }
}
