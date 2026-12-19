import Foundation
import PlatformCBridge
import Synchronization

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

struct EffectJournalFile: Codable {
    var version = 1
    var entries: [EffectJournalEntry] = []
}

public enum SystemEffectError: Error, Sendable, Equatable, CustomStringConvertible {
    case unreadableState(String)
    case writeFailed(String)
    /// The user maps the same key to something else; Rig leaves it alone.
    case conflictsWithUserMapping(HIDKeyMapping)
    case ownedByAnotherModule(String)
    /// The module's descriptor does not list this kind of effect.
    case notDeclared(SystemEffectKind)

    public var description: String {
        switch self {
        case .unreadableState(let what): return "could not read \(what)"
        case .writeFailed(let what): return "could not change \(what)"
        case .conflictsWithUserMapping(let mapping): return "another key mapping already uses source \(mapping)"
        case .ownedByAnotherModule(let owner): return "already held by \(owner)"
        case .notDeclared(let kind): return "\(kind.rawValue) is not declared in the module descriptor"
        }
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

public struct LiveSystemEffectsBackend: SystemEffectsBackend {
    private static let hidutil = URL(fileURLWithPath: "/usr/bin/hidutil")
    private static var linearKey: CFString { "com.apple.mouse.linear" as CFString }

    public init() {}

    public func readHIDMapping() -> [HIDKeyMapping]? {
        guard let result = try? ToolRunner.runBlocking(Self.hidutil, ["property", "--get", "UserKeyMapping"], timeout: .seconds(3)),
              result.succeeded else {
            return nil
        }
        return HIDUtilText.parseEffectiveMapping(result.stdoutString)
    }

    public func writeHIDMapping(_ mapping: [HIDKeyMapping]) -> Bool {
        let argument = HIDUtilText.setArgument(for: mapping)
        guard let result = try? ToolRunner.runBlocking(Self.hidutil, ["property", "--set", argument], timeout: .seconds(3)) else {
            return false
        }
        return result.succeeded
    }

    public func readPointer() -> PointerSettings? {
        let raw = CFPreferencesCopyAppValue(Self.linearKey, kCFPreferencesAnyApplication)
        let linear = raw.flatMap { $0 as? Bool }
        var scaling = 0.0
        return PointerSettings(linear: linear, scaling: RigGetMouseScaling(&scaling) ? scaling : nil)
    }

    public func applyLinearPointer() -> Bool {
        RigSetPointerLinear(true)
    }

    public func restorePointer(_ original: PointerSettings) -> Bool {
        let value: CFPropertyList? = original.linear.map { $0 ? kCFBooleanTrue : kCFBooleanFalse }
        CFPreferencesSetAppValue(Self.linearKey, value, kCFPreferencesAnyApplication)
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        if let scaling = original.scaling, scaling >= 0 {
            return RigSetMouseScaling(scaling)
        }
        return true
    }
}

// MARK: - Journal

/// What boot reconciliation did with one entry.
public struct EffectReconcileReport: Sendable, Equatable {
    public let effect: SystemEffect
    public let owner: String
    public let decision: EffectDecision
    public let succeeded: Bool
}

/// The write-ahead journal of persistent system changes (§5.2). All work runs on one
/// serial queue, `ai.minocorp.rig.core.effects`, so changes cannot reorder (C4).
public final class SystemEffects: Sendable {
    private struct State {
        var entries: [SystemEffect: EffectJournalEntry] = [:]
        var awaitingClaim: Set<SystemEffect> = []
        var loaded = false
    }

    private let journalURL: URL
    private let backend: any SystemEffectsBackend
    private let build: String
    private let queue = DispatchQueue(label: RigQueueLabel.core("effects"), qos: .userInitiated)
    private let state = Mutex(State())

    public init(
        journalURL: URL = RigPaths.standard.effectsJournal,
        backend: any SystemEffectsBackend = LiveSystemEffectsBackend(),
        build: String = SystemEffects.currentBuild
    ) {
        self.journalURL = journalURL
        self.backend = backend
        self.build = build
    }

    public static var currentBuild: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "dev"
    }

    public var entries: [EffectJournalEntry] {
        state.withLock { Array($0.entries.values) }.sorted { $0.appliedAt < $1.appliedAt }
    }

    private func onQueue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    // MARK: Boot

    /// Moves state written by Rig 2.2 and earlier into the journal (§13). Pass what
    /// UserDefaults held; the caller deletes the keys afterwards.
    ///
    /// - The Hyper key flag is not trusted (C1): only when the real mapping contains Rig's
    ///   Caps Lock to F18 pair, and the flag says Rig set it, does the pair become the
    ///   owner's. A pair the user set with another tool is left alone.
    /// - A saved mouse scaling means Rig turned on linear pointer movement.
    public func migrateLegacy(hyperkeyFlagWasSet: Bool, savedMouseScaling: Double?, owner: String) async {
        await onQueue { [self] in
            loadIfNeeded()
            var changed = false
            let hid = SystemEffect.hidKeyMapping(.capsLockToF18)
            if hyperkeyFlagWasSet,
               state.withLock({ $0.entries[hid] == nil }),
               let mapping = backend.readHIDMapping(),
               mapping.contains(.capsLockToF18) {
                insert(EffectJournalEntry(effect: hid, original: .hidKeyMapping(wasPresent: false), owner: owner, build: build, appliedAt: Date()))
                changed = true
            }
            if let savedMouseScaling, state.withLock({ $0.entries[.pointerLinear] == nil }) {
                let original = PointerSettings(linear: false, scaling: savedMouseScaling)
                insert(EffectJournalEntry(effect: .pointerLinear, original: .pointer(original), owner: owner, build: build, appliedAt: Date()))
                changed = true
            }
            if changed {
                persist()
            }
        }
    }

    /// Compares every journal entry with the real system before any module starts.
    public func reconcileAtBoot(ownerWillStart: @escaping @Sendable (String) -> Bool) async -> [EffectReconcileReport] {
        await onQueue { [self] in
            loadIfNeeded()
            let snapshot = state.withLock { Array($0.entries.values) }
            guard !snapshot.isEmpty else { return [] }
            let needsHID = snapshot.contains { $0.effect.kind == .hidKeyMapping }
            let needsPointer = snapshot.contains { $0.effect.kind == .pointerLinear }
            let hid = needsHID ? backend.readHIDMapping() : nil
            let pointer = needsPointer ? backend.readPointer() : nil
            var reports: [EffectReconcileReport] = []
            for entry in snapshot {
                let actual = EffectReconciler.actualState(of: entry.effect, hidMapping: hid, pointer: pointer)
                let decision = EffectReconciler.decide(entry: entry, actual: actual, ownerWillStart: ownerWillStart(entry.owner))
                var succeeded = true
                switch decision {
                case .awaitClaim:
                    state.withLock { _ = $0.awaitingClaim.insert(entry.effect) }
                case .revert:
                    succeeded = revert(entry)
                    if succeeded { remove(entry.effect) }
                case .forget:
                    remove(entry.effect)
                case .leave:
                    break
                }
                RigLog.effects.info("boot reconcile \(entry.effect.description, privacy: .public) owned by \(entry.owner, privacy: .public): \(String(describing: decision), privacy: .public)")
                reports.append(EffectReconcileReport(effect: entry.effect, owner: entry.owner, decision: decision, succeeded: succeeded))
            }
            persist()
            return reports
        }
    }

    /// Called after the owner's start finished (or failed): effects it did not hold again
    /// are reverted.
    public func finishClaims(owner: String) async {
        await onQueue { [self] in
            let unclaimed = state.withLock { s -> [EffectJournalEntry] in
                let mine = s.awaitingClaim.compactMap { s.entries[$0] }.filter { $0.owner == owner }
                for entry in mine { s.awaitingClaim.remove(entry.effect) }
                return mine
            }
            for entry in unclaimed where revert(entry) {
                remove(entry.effect)
            }
            if !unclaimed.isEmpty { persist() }
        }
    }

    // MARK: Hold and release

    /// Applies `effect` for `owner`, journaling it first. Re-applies when the journal says
    /// it is held but the system lost it (after a reboot, for example).
    public func hold(_ effect: SystemEffect, owner: String) async throws {
        let result: Result<Void, SystemEffectError> = await onQueue { [self] in
            loadIfNeeded()
            if let existing = state.withLock({ $0.entries[effect] }), existing.owner != owner {
                return .failure(.ownedByAnotherModule(existing.owner))
            }
            state.withLock { _ = $0.awaitingClaim.remove(effect) }
            switch effect {
            case .hidKeyMapping(let pair):
                guard let current = backend.readHIDMapping() else {
                    return .failure(.unreadableState("hidutil UserKeyMapping"))
                }
                let existing = state.withLock { $0.entries[effect] }
                switch HIDMappingMerge.adding(pair, to: current) {
                case .unchanged:
                    if existing == nil {
                        insert(EffectJournalEntry(effect: effect, original: .hidKeyMapping(wasPresent: true), owner: owner, build: build, appliedAt: Date()))
                        persist()
                    }
                    return .success(())
                case .conflict(let clash):
                    return .failure(.conflictsWithUserMapping(clash))
                case .updated(let next):
                    if existing == nil {
                        insert(EffectJournalEntry(effect: effect, original: .hidKeyMapping(wasPresent: false), owner: owner, build: build, appliedAt: Date()))
                        persist()
                    }
                    guard backend.writeHIDMapping(next) else {
                        if existing == nil {
                            remove(effect)
                            persist()
                        }
                        return .failure(.writeFailed("hidutil UserKeyMapping"))
                    }
                    return .success(())
                }
            case .pointerLinear:
                guard let current = backend.readPointer() else {
                    return .failure(.unreadableState("pointer settings"))
                }
                if state.withLock({ $0.entries[effect] }) == nil {
                    if current.linear == true {
                        // Already linear by the user's choice; nothing of Rig's to undo later.
                        return .success(())
                    }
                    insert(EffectJournalEntry(effect: effect, original: .pointer(current), owner: owner, build: build, appliedAt: Date()))
                    persist()
                } else if current.linear == true {
                    return .success(())
                }
                guard backend.applyLinearPointer() else {
                    return .failure(.writeFailed("pointer settings"))
                }
                return .success(())
            }
        }
        try result.get()
    }

    /// Reverts `effect` if `owner` holds it and the system still shows Rig's change.
    public func release(_ effect: SystemEffect, owner: String) async {
        await onQueue { [self] in
            loadIfNeeded()
            guard let entry = state.withLock({ $0.entries[effect] }), entry.owner == owner else { return }
            if revert(entry) {
                remove(effect)
                persist()
            }
        }
    }

    public func releaseAll(owner: String) async {
        await onQueue { [self] in
            loadIfNeeded()
            let mine = state.withLock { s in s.entries.values.filter { $0.owner == owner } }
            for entry in mine where revert(entry) {
                remove(entry.effect)
            }
            if !mine.isEmpty { persist() }
        }
    }

    /// For quitting when module stops ran out of time (§3.3).
    public func releaseEverything() async {
        await onQueue { [self] in
            loadIfNeeded()
            let all = state.withLock { Array($0.entries.values) }
            for entry in all where revert(entry) {
                remove(entry.effect)
            }
            if !all.isEmpty { persist() }
        }
    }

    // MARK: Queue-confined helpers

    private func revert(_ entry: EffectJournalEntry) -> Bool {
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

    private func insert(_ entry: EffectJournalEntry) {
        state.withLock { $0.entries[entry.effect] = entry }
    }

    private func remove(_ effect: SystemEffect) {
        state.withLock { s in
            s.entries[effect] = nil
            s.awaitingClaim.remove(effect)
        }
    }

    private func loadIfNeeded() {
        guard !state.withLock({ $0.loaded }) else { return }
        var loaded: [SystemEffect: EffectJournalEntry] = [:]
        if let data = try? Data(contentsOf: journalURL) {
            if let file = try? JSONDecoder.effects.decode(EffectJournalFile.self, from: data) {
                for entry in file.entries {
                    loaded[entry.effect] = entry
                }
            } else {
                let backup = journalURL.deletingLastPathComponent()
                    .appendingPathComponent("effects.corrupt-\(Int(Date().timeIntervalSince1970)).json")
                try? FileManager.default.copyItem(at: journalURL, to: backup)
                RigLog.effects.error("effects journal unreadable; kept a copy")
            }
        }
        state.withLock { s in
            s.entries = loaded
            s.loaded = true
        }
    }

    private func persist() {
        let file = EffectJournalFile(entries: entries)
        do {
            try FileManager.default.createDirectory(at: journalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder.effects.encode(file)
            try data.write(to: journalURL, options: .atomic)
        } catch {
            RigLog.effects.error("could not write the effects journal: \(error.localizedDescription, privacy: .public)")
        }
    }
}

extension JSONEncoder {
    static var effects: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

extension JSONDecoder {
    static var effects: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
