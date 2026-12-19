import Foundation

/// `Contents/Resources/CrashAttribution.json`, written at build time by
/// `scripts/gen-crash-attribution.py` from the link map (§2.3). Ranges are offsets from
/// the image base, sorted and non-overlapping; code outside every range is core.
public struct CrashAttributionMap: Codable, Sendable, Equatable {
    public struct Range: Codable, Sendable, Equatable {
        public var module: String
        public var start: UInt64
        /// Exclusive.
        public var end: UInt64

        public init(module: String, start: UInt64, end: UInt64) {
            self.module = module
            self.start = start
            self.end = end
        }
    }

    public var uuid: String
    public var imageBase: UInt64
    public var ranges: [Range]
    /// Every module ID the build knows, with code or not. Queue labels are only trusted
    /// for these.
    public var modules: [String]?

    public init(uuid: String, imageBase: UInt64, ranges: [Range], modules: [String]? = nil) {
        self.uuid = uuid
        self.imageBase = imageBase
        self.ranges = ranges.sorted { $0.start < $1.start }
        self.modules = modules
    }

    public static let fileName = "CrashAttribution.json"

    public static func load(from url: URL) -> CrashAttributionMap? {
        guard let data = try? Data(contentsOf: url),
              var map = try? JSONDecoder().decode(CrashAttributionMap.self, from: data) else {
            return nil
        }
        map.ranges.sort { $0.start < $1.start }
        return map
    }

    public var normalizedUUID: String { CrashReportParser.normalizeUUID(uuid) }

    /// The module whose range holds `offset`, or nil for core code.
    public func module(atOffset offset: UInt64) -> String? {
        var low = 0
        var high = ranges.count - 1
        while low <= high {
            let mid = low + (high - low) / 2
            let range = ranges[mid]
            if offset < range.start {
                high = mid - 1
            } else if offset >= range.end {
                low = mid + 1
            } else {
                return range.module == CrashCulprit.core ? nil : range.module
            }
        }
        return nil
    }

    /// Module IDs named by the map.
    public var knownModules: Set<String> {
        var ids = Set(modules ?? [])
        for range in ranges where range.module != CrashCulprit.core {
            ids.insert(range.module)
        }
        return ids
    }
}

public enum CrashCulprit {
    /// CoreKit, CoreUI, RigIPC, RecoveryKit or the app target.
    public static let core = "core"
    /// Nothing points anywhere.
    public static let unknown = "unknown"

    public static func isModule(_ id: String) -> Bool {
        id != core && id != unknown
    }
}

public enum AttributionConfidence: String, Codable, Sendable, Equatable {
    /// A Rig frame inside a module's address range (or only core frames).
    case high
    /// No usable Rig frame; the crashed thread's queue or name label names a module.
    case medium
    case low
}

/// Which part of the report decided the culprit.
public enum AttributionEvidence: String, Codable, Sendable, Equatable {
    case exceptionBacktrace
    case crashedThread
    case coreFrames
    case queueLabel
    case none
}

public struct CrashAttributionResult: Codable, Sendable, Equatable {
    public var module: String
    public var confidence: AttributionConfidence
    public var evidence: AttributionEvidence
    /// The crashed thread's queue label or name.
    public var queue: String?

    public init(module: String, confidence: AttributionConfidence, evidence: AttributionEvidence, queue: String?) {
        self.module = module
        self.confidence = confidence
        self.evidence = evidence
        self.queue = queue
    }
}

/// Decides which module crashed Rig (§2.3). Pure; never traps.
public enum CrashAttributor {
    /// 1. When the map's UUID matches an image in the report, walk the frames of
    ///    `lastExceptionBacktrace` (Objective-C exceptions, including AppKit's
    ///    `asiBacktraces`) and then the crashed thread.
    ///    The first Rig frame inside a module range names the module (high).
    /// 2. Rig frames that are all core give `core` (high).
    /// 3. With no usable Rig frame, a queue or thread label
    ///    `ai.minocorp.rig.<moduleID>.` names the module (medium).
    /// 4. Otherwise `unknown`.
    public static func attribute(
        _ report: CrashReport,
        map: CrashAttributionMap?,
        knownModules: Set<String> = []
    ) -> CrashAttributionResult {
        let crashed = report.crashedThread
        let label = crashed?.label

        if let map, let rigIndex = report.images.firstIndex(where: { $0.uuid == map.normalizedUUID }) {
            var sawRigFrame = false
            let sources: [(AttributionEvidence, [CrashReport.Frame])] = [
                (.exceptionBacktrace, report.lastExceptionBacktrace),
                (.crashedThread, crashed?.frames ?? []),
            ]
            for (evidence, frames) in sources {
                for frame in frames where frame.imageIndex == rigIndex {
                    guard let offset = frame.imageOffset else { continue }
                    sawRigFrame = true
                    if let module = map.module(atOffset: offset) {
                        return CrashAttributionResult(module: module, confidence: .high, evidence: evidence, queue: label)
                    }
                }
            }
            if sawRigFrame {
                return CrashAttributionResult(module: CrashCulprit.core, confidence: .high, evidence: .coreFrames, queue: label)
            }
        }

        var known = knownModules
        if let map {
            known.formUnion(map.knownModules)
        }
        for candidate in [crashed?.queue, crashed?.name].compactMap({ $0 }) {
            guard let module = RigQueueLabel.moduleID(fromLabel: candidate) else { continue }
            if known.isEmpty || known.contains(module) {
                return CrashAttributionResult(module: module, confidence: .medium, evidence: .queueLabel, queue: label)
            }
        }
        return CrashAttributionResult(module: CrashCulprit.unknown, confidence: .low, evidence: .none, queue: label)
    }
}
