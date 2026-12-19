import Foundation

// The pure half of the SystemEffects journal (§5.2): the journaled types, the hidutil text
// parser, the merge rules, the boot decision table and the revert step. CoreKit's
// `SystemEffects` runs them for the app; RigSupervisor runs them after an unclean exit.

// MARK: - Effects

/// Kinds of system change a module may own (§5.1). Process-scoped changes (IOPM
/// assertions, gamma, virtual displays, audio taps) are not listed: the OS undoes them.
public enum SystemEffectKind: String, Codable, Sendable, CaseIterable, Hashable {
    /// `hidutil UserKeyMapping`, until logout. Journaled by the app.
    case hidKeyMapping
    /// `com.apple.mouse.linear` and mouse scaling, persistent. Journaled by the app.
    case pointerLinear
    /// `pmset disablesleep`, persistent across reboots. Held per connection by RigSystemHelper (§5.3).
    case clamshellSleep
}

/// One HID usage remap, as `hidutil` spells it.
public struct HIDKeyMapping: Codable, Hashable, Sendable, CustomStringConvertible {
    public let src: UInt64
    public let dst: UInt64

    public init(src: UInt64, dst: UInt64) {
        self.src = src
        self.dst = dst
    }

    /// Caps Lock (0x700000039) to F18 (0x70000006D), for the Hyper key.
    public static let capsLockToF18 = HIDKeyMapping(src: 0x7_0000_0039, dst: 0x7_0000_006D)

    public var description: String { "0x\(String(src, radix: 16))->0x\(String(dst, radix: 16))" }
}

/// A journaled system change.
public enum SystemEffect: Codable, Hashable, Sendable, CustomStringConvertible {
    case hidKeyMapping(HIDKeyMapping)
    case pointerLinear

    public var kind: SystemEffectKind {
        switch self {
        case .hidKeyMapping: return .hidKeyMapping
        case .pointerLinear: return .pointerLinear
        }
    }

    public var description: String {
        switch self {
        case .hidKeyMapping(let mapping): return "hidKeyMapping(\(mapping))"
        case .pointerLinear: return "pointerLinear"
        }
    }
}

public struct PointerSettings: Codable, Hashable, Sendable {
    /// `com.apple.mouse.linear`; nil when the key is not set.
    public var linear: Bool?
    /// Mouse acceleration; nil when it could not be read.
    public var scaling: Double?

    public init(linear: Bool?, scaling: Double?) {
        self.linear = linear
        self.scaling = scaling
    }
}

/// What was there before Rig changed it.
public enum EffectOriginal: Codable, Hashable, Sendable {
    /// Whether the mapping already contained the pair. If it did, Rig did not add it and
    /// will not remove it.
    case hidKeyMapping(wasPresent: Bool)
    case pointer(PointerSettings)
}

/// A line of `runtime/effects.json`, written before the change is made (§5.2).
public struct EffectJournalEntry: Codable, Hashable, Sendable {
    public var effect: SystemEffect
    public var original: EffectOriginal
    public var owner: String
    public var build: String
    public var appliedAt: Date

    public init(effect: SystemEffect, original: EffectOriginal, owner: String, build: String, appliedAt: Date) {
        self.effect = effect
        self.original = original
        self.owner = owner
        self.build = build
        self.appliedAt = appliedAt
    }
}

/// The on-disk shape of `runtime/effects.json`.
package struct EffectJournalFile: Codable, Sendable {
    package var version = 1
    package var entries: [EffectJournalEntry] = []

    package init(version: Int = 1, entries: [EffectJournalEntry] = []) {
        self.version = version
        self.entries = entries
    }
}

// MARK: - hidutil text (pure)

/// `hidutil property --get UserKeyMapping` prints one row per HID service:
///
///     RegistryID  Key              Value
///     100000e1e   UserKeyMapping   (null)
///     100000df6   UserKeyMapping   (
///             {
///             HIDKeyboardModifierMappingDst = 30064771181;
///             HIDKeyboardModifierMappingSrc = 30064771129;
///         }
///     )
///
/// `(null)` means never set on that service (virtual keyboards stay that way even after a
/// global set), `(\n)` is an empty list. A reboot clears everything.
public enum HIDUtilText {
    /// Per-service lists; nil values are services that report `(null)`. Returns nil when
    /// the text cannot be understood, so callers never overwrite a mapping they could not read.
    public static func parseServices(_ output: String) -> [(registryID: String, mapping: [HIDKeyMapping]?)]? {
        var rows: [(String, String)] = []
        var currentID: String?
        var currentValue = ""
        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            if fields.count >= 2, fields[1] == "UserKeyMapping", isRegistryID(fields[0]) {
                if let id = currentID {
                    rows.append((id, currentValue))
                }
                currentID = String(fields[0])
                currentValue = fields.count == 3 ? String(fields[2]) : ""
                continue
            }
            if currentID == nil {
                // The header line, or blank lines before the first row.
                continue
            }
            currentValue += "\n" + line
        }
        if let id = currentID {
            rows.append((id, currentValue))
        }

        if rows.isEmpty {
            // Older formats print the bare value.
            let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == "(null)" { return [] }
            guard let mapping = parseList(trimmed) else { return nil }
            return [("", mapping)]
        }

        var services: [(registryID: String, mapping: [HIDKeyMapping]?)] = []
        for (id, value) in rows {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == "(null)" {
                services.append((id, nil))
                continue
            }
            guard let mapping = parseList(trimmed) else { return nil }
            services.append((id, mapping))
        }
        return services
    }

    /// The user's mapping: the union, in first-seen order, of every service that has one.
    public static func parseEffectiveMapping(_ output: String) -> [HIDKeyMapping]? {
        guard let services = parseServices(output) else { return nil }
        var result: [HIDKeyMapping] = []
        for service in services {
            for mapping in service.mapping ?? [] where !result.contains(mapping) {
                result.append(mapping)
            }
        }
        return result
    }

    /// Parses an old-style plist array of dictionaries, or nil if it is not one.
    static func parseList(_ text: String) -> [HIDKeyMapping]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("("), trimmed.hasSuffix(")") else { return nil }
        var result: [HIDKeyMapping] = []
        var rest = Substring(trimmed.dropFirst().dropLast())
        while let open = rest.firstIndex(of: "{") {
            guard let close = rest[open...].firstIndex(of: "}") else { return nil }
            let body = rest[rest.index(after: open)..<close]
            guard let src = number(after: "HIDKeyboardModifierMappingSrc", in: body),
                  let dst = number(after: "HIDKeyboardModifierMappingDst", in: body) else {
                return nil
            }
            result.append(HIDKeyMapping(src: src, dst: dst))
            rest = rest[rest.index(after: close)...]
        }
        return result
    }

    private static func number(after key: String, in body: Substring) -> UInt64? {
        guard let keyRange = body.range(of: key) else { return nil }
        var tail = body[keyRange.upperBound...].drop { $0 == " " || $0 == "\t" || $0 == "\n" }
        guard tail.first == "=" else { return nil }
        tail = tail.dropFirst().drop { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\"" }
        let token = tail.prefix { $0.isHexDigit || $0 == "x" || $0 == "X" }
        if token.hasPrefix("0x") || token.hasPrefix("0X") {
            return UInt64(token.dropFirst(2), radix: 16)
        }
        return UInt64(token)
    }

    private static func isRegistryID(_ token: Substring) -> Bool {
        let digits = token.hasPrefix("0x") ? token.dropFirst(2) : token
        return !digits.isEmpty && digits.allSatisfy(\.isHexDigit)
    }

    /// The JSON argument for `hidutil property --set`.
    public static func setArgument(for mapping: [HIDKeyMapping]) -> String {
        let items = mapping.map {
            "{\"HIDKeyboardModifierMappingSrc\":\($0.src),\"HIDKeyboardModifierMappingDst\":\($0.dst)}"
        }
        return "{\"UserKeyMapping\":[\(items.joined(separator: ","))]}"
    }
}

/// Adding and removing Rig's pair without touching the user's mappings (C4).
public enum HIDMappingMerge {
    public enum AddResult: Equatable, Sendable {
        case unchanged
        case updated([HIDKeyMapping])
        case conflict(HIDKeyMapping)
    }

    public static func adding(_ pair: HIDKeyMapping, to current: [HIDKeyMapping]) -> AddResult {
        if current.contains(pair) { return .unchanged }
        if let clash = current.first(where: { $0.src == pair.src }) {
            return .conflict(clash)
        }
        return .updated(current + [pair])
    }

    /// nil when the pair is not there.
    public static func removing(_ pair: HIDKeyMapping, from current: [HIDKeyMapping]) -> [HIDKeyMapping]? {
        guard current.contains(pair) else { return nil }
        return current.filter { $0 != pair }
    }
}

// MARK: - Reconcile (pure)

/// The real state of an effect, read from the system.
public enum EffectActualState: Sendable, Equatable {
    /// Could not be read; leave everything alone and try again later.
    case unknown
    /// Rig's change is in place.
    case present
    /// Rig's change is gone: rebooted, logged out, or the user changed it since.
    case absent
}

public enum EffectDecision: Sendable, Equatable {
    /// The owner starts soon and decides; revert if it does not hold the effect again.
    case awaitClaim
    case revert
    /// Nothing of Rig's is left (or it was never Rig's); drop the entry.
    case forget
    /// Could not read the state; keep the entry for the next boot.
    case leave
}

public enum EffectReconciler {
    /// The boot table (§5.2). It reads the real state, never a cached flag (C1).
    ///
    /// | real state | owner will start | decision |
    /// |---|---|---|
    /// | unknown | any | leave |
    /// | absent | any | forget |
    /// | present, but the user had it before Rig | any | forget |
    /// | present | yes | awaitClaim |
    /// | present | no | revert |
    public static func decide(entry: EffectJournalEntry, actual: EffectActualState, ownerWillStart: Bool) -> EffectDecision {
        switch actual {
        case .unknown:
            return .leave
        case .absent:
            return .forget
        case .present:
            if case .hidKeyMapping(wasPresent: true) = entry.original {
                return .forget
            }
            return ownerWillStart ? .awaitClaim : .revert
        }
    }

    public static func actualState(of effect: SystemEffect, hidMapping: [HIDKeyMapping]?, pointer: PointerSettings?) -> EffectActualState {
        switch effect {
        case .hidKeyMapping(let pair):
            guard let hidMapping else { return .unknown }
            return hidMapping.contains(pair) ? .present : .absent
        case .pointerLinear:
            guard let pointer else { return .unknown }
            return pointer.linear == true ? .present : .absent
        }
    }
}

// MARK: - Backend

/// Reads and writes the real system state. The live one runs `hidutil` and writes pointer
/// preferences; tests use fakes.
public protocol SystemEffectsBackend: Sendable {
    func readHIDMapping() -> [HIDKeyMapping]?
    func writeHIDMapping(_ mapping: [HIDKeyMapping]) -> Bool
    func readPointer() -> PointerSettings?
    /// Rig's change: linear on, acceleration off.
    func applyLinearPointer() -> Bool
    func restorePointer(_ original: PointerSettings) -> Bool
}

// MARK: - Revert and file IO

/// What reverting one journal entry did.
public struct EffectRevertReport: Sendable, Equatable {
    public let effect: SystemEffect
    public let owner: String
    public let reverted: Bool

    public init(effect: SystemEffect, owner: String, reverted: Bool) {
        self.effect = effect
        self.owner = owner
        self.reverted = reverted
    }
}

public enum EffectReverter {
    /// Undoes one entry if the system still shows Rig's change. True when nothing of Rig's
    /// is left afterwards, so the entry can be dropped.
    public static func revert(_ entry: EffectJournalEntry, backend: any SystemEffectsBackend) -> Bool {
        switch (entry.effect, entry.original) {
        case (.hidKeyMapping(let pair), .hidKeyMapping(let wasPresent)):
            if wasPresent { return true }
            guard let current = backend.readHIDMapping() else { return false }
            guard let next = HIDMappingMerge.removing(pair, from: current) else { return true }
            return backend.writeHIDMapping(next)
        case (.pointerLinear, .pointer(let original)):
            guard let current = backend.readPointer() else { return false }
            // Only undo it if it is still Rig's change (C9).
            guard current.linear == true else { return true }
            return backend.restorePointer(original)
        default:
            return true
        }
    }

    /// Reverts every entry of the journal at `url` and rewrites it with the entries that
    /// could not be reverted. Used by the supervisor right after the app exits uncleanly;
    /// the app is gone, so nothing else writes the journal meanwhile. A journal that cannot
    /// be read is left alone for the app's own boot reconcile.
    public static func revertJournal(at url: URL, backend: any SystemEffectsBackend) -> [EffectRevertReport] {
        guard case .loaded(let entries) = EffectJournalIO.load(url), !entries.isEmpty else { return [] }
        var reports: [EffectRevertReport] = []
        var kept: [EffectJournalEntry] = []
        for entry in entries {
            let reverted = revert(entry, backend: backend)
            if !reverted {
                kept.append(entry)
            }
            reports.append(EffectRevertReport(effect: entry.effect, owner: entry.owner, reverted: reverted))
        }
        try? EffectJournalIO.save(kept, to: url)
        return reports
    }
}

public enum EffectJournalIO {
    public enum LoadResult: Sendable, Equatable {
        case missing
        case loaded([EffectJournalEntry])
        case corrupt
    }

    public static func load(_ url: URL) -> LoadResult {
        guard let data = try? Data(contentsOf: url) else { return .missing }
        guard let file = try? JSONDecoder.effects.decode(EffectJournalFile.self, from: data) else { return .corrupt }
        return .loaded(file.entries)
    }

    public static func save(_ entries: [EffectJournalEntry], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder.effects.encode(EffectJournalFile(entries: entries.sorted { $0.appliedAt < $1.appliedAt }))
        try data.write(to: url, options: .atomic)
    }
}

extension JSONEncoder {
    package static var effects: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

extension JSONDecoder {
    package static var effects: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
