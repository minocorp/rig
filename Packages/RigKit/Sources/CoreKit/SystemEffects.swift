import Foundation
import PlatformCBridge
import Synchronization

// MARK: - Errors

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
        case .unreadableState(let what): return String(localized: "could not read \(what)")
        case .writeFailed(let what): return String(localized: "could not change \(what)")
        case .conflictsWithUserMapping(let mapping): return String(localized: "another app already changed this key (\(String(describing: mapping)))")
        case .ownedByAnotherModule(let owner): return String(localized: "already held by \(owner)")
        case .notDeclared(let kind): return "\(kind.rawValue) is not declared in the module descriptor"
        }
    }
}

// MARK: - Live backend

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
        EffectReverter.revert(entry, backend: backend)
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
