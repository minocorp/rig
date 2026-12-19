import Foundation
import Synchronization
import Testing
@testable import CoreKit

enum HIDFixtures {
    /// Captured on macOS 27.3 with no mapping set (trimmed to five services).
    static let neverSet = """
RegistryID  Key                   Value
100000e1e   UserKeyMapping   (null)
100000df6   UserKeyMapping   (null)
100000dce   UserKeyMapping   (null)
100000da6   UserKeyMapping   (null)
100000d7e   UserKeyMapping   (null)
"""

    /// Two virtual keyboards stay (null) after a global set; the real ones show the list.
    static let userAndRig = """
    RegistryID  Key                   Value
    100000e1e   UserKeyMapping   (null)
    100000df6   UserKeyMapping   (
            {
            HIDKeyboardModifierMappingDst = 30064771300;
            HIDKeyboardModifierMappingSrc = 30064771299;
        },
            {
            HIDKeyboardModifierMappingDst = 30064771181;
            HIDKeyboardModifierMappingSrc = 30064771129;
        }
    )
    100000dce   UserKeyMapping   (null)
    100000da6   UserKeyMapping   (
            {
            HIDKeyboardModifierMappingDst = 30064771300;
            HIDKeyboardModifierMappingSrc = 30064771299;
        },
            {
            HIDKeyboardModifierMappingDst = 30064771181;
            HIDKeyboardModifierMappingSrc = 30064771129;
        }
    )

    """

    /// After \`--set '{"UserKeyMapping":[]}'\`.
    static let emptyList = """
    RegistryID  Key                   Value
    100000e1e   UserKeyMapping   (null)
    100000df6   UserKeyMapping   (
    )

    """

    static let hexValues = """
    RegistryID  Key                   Value
    100000df6   UserKeyMapping   (
            {
            HIDKeyboardModifierMappingDst = 0x70000006D;
            HIDKeyboardModifierMappingSrc = 0x700000039;
        }
    )
    """
}

@Suite("hidutil text")
struct HIDUtilTextTests {
    @Test func neverSetMeansNoMapping() throws {
        let services = try #require(HIDUtilText.parseServices(HIDFixtures.neverSet))
        #expect(services.count == 5)
        #expect(services.allSatisfy { $0.mapping == nil })
        #expect(HIDUtilText.parseEffectiveMapping(HIDFixtures.neverSet) == [])
    }

    @Test func readsTheListFromEveryServiceThatHasOne() throws {
        let services = try #require(HIDUtilText.parseServices(HIDFixtures.userAndRig))
        #expect(services.count == 4)
        #expect(services.filter { $0.mapping == nil }.count == 2)
        let effective = try #require(HIDUtilText.parseEffectiveMapping(HIDFixtures.userAndRig))
        #expect(effective == [HIDKeyMapping(src: 30064771299, dst: 30064771300), .capsLockToF18])
    }

    @Test func anEmptyListIsEmpty() {
        #expect(HIDUtilText.parseEffectiveMapping(HIDFixtures.emptyList) == [])
    }

    @Test func hexNumbersAreAccepted() {
        #expect(HIDUtilText.parseEffectiveMapping(HIDFixtures.hexValues) == [.capsLockToF18])
    }

    @Test func unreadableTextIsNilNotEmpty() {
        let broken = """
        RegistryID  Key                   Value
        100000df6   UserKeyMapping   (
                {
                HIDKeyboardModifierMappingSrc = 30064771129;
            }
        )
        """
        #expect(HIDUtilText.parseEffectiveMapping(broken) == nil)
        #expect(HIDUtilText.parseEffectiveMapping("RegistryID  Key  Value\n100000df6   UserKeyMapping   garbage") == nil)
    }

    @Test func theBareFormatStillParses() {
        #expect(HIDUtilText.parseEffectiveMapping("(null)") == [])
        #expect(HIDUtilText.parseEffectiveMapping("(\n    {\n HIDKeyboardModifierMappingDst = 30064771181;\n HIDKeyboardModifierMappingSrc = 30064771129;\n }\n)") == [.capsLockToF18])
    }

    @Test func setArgumentListsEveryPair() {
        let user = HIDKeyMapping(src: 1, dst: 2)
        #expect(HIDUtilText.setArgument(for: []) == #"{"UserKeyMapping":[]}"#)
        #expect(HIDUtilText.setArgument(for: [user, .capsLockToF18])
            == #"{"UserKeyMapping":[{"HIDKeyboardModifierMappingSrc":1,"HIDKeyboardModifierMappingDst":2},{"HIDKeyboardModifierMappingSrc":30064771129,"HIDKeyboardModifierMappingDst":30064771181}]}"#)
    }
}

@Suite("hidutil merge")
struct HIDMappingMergeTests {
    let user = HIDKeyMapping(src: 30064771299, dst: 30064771300)

    @Test func addingKeepsTheUsersMappings() {
        #expect(HIDMappingMerge.adding(.capsLockToF18, to: [user]) == .updated([user, .capsLockToF18]))
        #expect(HIDMappingMerge.adding(.capsLockToF18, to: []) == .updated([.capsLockToF18]))
    }

    @Test func addingWhatIsThereChangesNothing() {
        #expect(HIDMappingMerge.adding(.capsLockToF18, to: [user, .capsLockToF18]) == .unchanged)
    }

    @Test func aUserMappingOfTheSameKeyWins() {
        let userCaps = HIDKeyMapping(src: HIDKeyMapping.capsLockToF18.src, dst: 0x7_0000_0029)
        #expect(HIDMappingMerge.adding(.capsLockToF18, to: [userCaps]) == .conflict(userCaps))
    }

    @Test func removingTakesOnlyRigsPair() {
        #expect(HIDMappingMerge.removing(.capsLockToF18, from: [user, .capsLockToF18]) == [user])
        #expect(HIDMappingMerge.removing(.capsLockToF18, from: [user]) == nil)
    }
}

@Suite("Effect reconcile table")
struct EffectReconcilerTests {
    func entry(_ original: EffectOriginal, effect: SystemEffect = .hidKeyMapping(.capsLockToF18)) -> EffectJournalEntry {
        EffectJournalEntry(effect: effect, original: original, owner: "input", build: "1", appliedAt: Date())
    }

    @Test func table() {
        let rigs = entry(.hidKeyMapping(wasPresent: false))
        let users = entry(.hidKeyMapping(wasPresent: true))
        #expect(EffectReconciler.decide(entry: rigs, actual: .unknown, ownerWillStart: false) == .leave)
        #expect(EffectReconciler.decide(entry: rigs, actual: .unknown, ownerWillStart: true) == .leave)
        #expect(EffectReconciler.decide(entry: rigs, actual: .absent, ownerWillStart: true) == .forget)
        #expect(EffectReconciler.decide(entry: rigs, actual: .absent, ownerWillStart: false) == .forget)
        #expect(EffectReconciler.decide(entry: rigs, actual: .present, ownerWillStart: true) == .awaitClaim)
        #expect(EffectReconciler.decide(entry: rigs, actual: .present, ownerWillStart: false) == .revert)
        #expect(EffectReconciler.decide(entry: users, actual: .present, ownerWillStart: false) == .forget)
    }

    @Test func actualStateComesFromTheSystemNotAFlag() {
        #expect(EffectReconciler.actualState(of: .hidKeyMapping(.capsLockToF18), hidMapping: nil, pointer: nil) == .unknown)
        #expect(EffectReconciler.actualState(of: .hidKeyMapping(.capsLockToF18), hidMapping: [], pointer: nil) == .absent)
        #expect(EffectReconciler.actualState(of: .hidKeyMapping(.capsLockToF18), hidMapping: [.capsLockToF18], pointer: nil) == .present)
        #expect(EffectReconciler.actualState(of: .pointerLinear, hidMapping: nil, pointer: PointerSettings(linear: true, scaling: -1)) == .present)
        #expect(EffectReconciler.actualState(of: .pointerLinear, hidMapping: nil, pointer: PointerSettings(linear: nil, scaling: 0.6875)) == .absent)
    }
}

/// An in-memory system. `journalOnWrite` records what the journal said at each write, to
/// check that the journal is written first.
final class FakeEffectsBackend: SystemEffectsBackend, Sendable {
    struct World: Sendable {
        var hid: [HIDKeyMapping] = []
        var pointer = PointerSettings(linear: nil, scaling: 0.6875)
        var hidReadable = true
        var writes = 0
        var journalAtWrite: [String] = []
    }

    let world = Mutex(World())
    let journalURL: URL

    init(journalURL: URL) {
        self.journalURL = journalURL
    }

    func readHIDMapping() -> [HIDKeyMapping]? {
        world.withLock { $0.hidReadable ? $0.hid : nil }
    }

    func writeHIDMapping(_ mapping: [HIDKeyMapping]) -> Bool {
        let journal = (try? String(contentsOf: journalURL, encoding: .utf8)) ?? ""
        world.withLock {
            $0.hid = mapping
            $0.writes += 1
            $0.journalAtWrite.append(journal)
        }
        return true
    }

    func readPointer() -> PointerSettings? {
        world.withLock { $0.pointer }
    }

    func applyLinearPointer() -> Bool {
        world.withLock { $0.pointer = PointerSettings(linear: true, scaling: -1) }
        return true
    }

    func restorePointer(_ original: PointerSettings) -> Bool {
        world.withLock { $0.pointer = original }
        return true
    }
}

@Suite("SystemEffects journal")
struct SystemEffectsTests {
    let user = HIDKeyMapping(src: 30064771299, dst: 30064771300)

    func make() -> (SystemEffects, FakeEffectsBackend, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rig-effects-\(UUID().uuidString)")
        let url = dir.appendingPathComponent("effects.json")
        let backend = FakeEffectsBackend(journalURL: url)
        return (SystemEffects(journalURL: url, backend: backend, build: "42"), backend, url)
    }

    @Test func holdJournalsBeforeChangingTheSystemAndKeepsUserMappings() async throws {
        let (effects, backend, _) = make()
        backend.world.withLock { $0.hid = [user] }
        try await effects.hold(.hidKeyMapping(.capsLockToF18), owner: "input")
        let world = backend.world.withLock { $0 }
        #expect(world.hid == [user, .capsLockToF18])
        #expect(world.journalAtWrite.first?.contains("input") == true)
        #expect(effects.entries.count == 1)

        await effects.release(.hidKeyMapping(.capsLockToF18), owner: "input")
        #expect(backend.world.withLock { $0.hid } == [user])
        #expect(effects.entries.isEmpty)
    }

    @Test func holdingAgainAfterARebootReapplies() async throws {
        let (effects, backend, _) = make()
        try await effects.hold(.hidKeyMapping(.capsLockToF18), owner: "input")
        backend.world.withLock { $0.hid = [] } // reboot
        try await effects.hold(.hidKeyMapping(.capsLockToF18), owner: "input")
        #expect(backend.world.withLock { $0.hid } == [.capsLockToF18])
    }

    @Test func aConflictingUserMappingIsNotOverwritten() async {
        let (effects, backend, _) = make()
        let userCaps = HIDKeyMapping(src: HIDKeyMapping.capsLockToF18.src, dst: 0x7_0000_0029)
        backend.world.withLock { $0.hid = [userCaps] }
        await #expect(throws: SystemEffectError.conflictsWithUserMapping(userCaps)) {
            try await effects.hold(.hidKeyMapping(.capsLockToF18), owner: "input")
        }
        #expect(backend.world.withLock { $0.hid } == [userCaps])
        #expect(effects.entries.isEmpty)
    }

    @Test func aPairTheUserAlreadyHadIsNeverRemoved() async throws {
        let (effects, backend, _) = make()
        backend.world.withLock { $0.hid = [.capsLockToF18] }
        try await effects.hold(.hidKeyMapping(.capsLockToF18), owner: "input")
        await effects.release(.hidKeyMapping(.capsLockToF18), owner: "input")
        #expect(backend.world.withLock { $0.hid } == [.capsLockToF18])
        #expect(backend.world.withLock { $0.writes } == 0)
    }

    @Test func bootRevertsEffectsWhoseOwnerWillNotStart() async throws {
        let (effects, backend, url) = make()
        backend.world.withLock { $0.hid = [user] }
        try await effects.hold(.hidKeyMapping(.capsLockToF18), owner: "input")
        // A crash: the next launch reads the journal fresh.
        let next = SystemEffects(journalURL: url, backend: backend, build: "42")
        let reports = await next.reconcileAtBoot { _ in false }
        #expect(reports.map(\.decision) == [.revert])
        #expect(backend.world.withLock { $0.hid } == [user])
        #expect(next.entries.isEmpty)
    }

    @Test func bootWaitsForTheOwnerAndRevertsWhatItDoesNotClaim() async throws {
        let (effects, backend, url) = make()
        try await effects.hold(.hidKeyMapping(.capsLockToF18), owner: "input")
        try await effects.hold(.pointerLinear, owner: "input")

        let next = SystemEffects(journalURL: url, backend: backend, build: "43")
        let reports = await next.reconcileAtBoot { $0 == "input" }
        #expect(Set(reports.map(\.decision)) == [.awaitClaim])
        // The owner starts and holds only the key mapping again.
        try await next.hold(.hidKeyMapping(.capsLockToF18), owner: "input")
        await next.finishClaims(owner: "input")
        let world = backend.world.withLock { $0 }
        #expect(world.hid == [.capsLockToF18])
        #expect(world.pointer == PointerSettings(linear: nil, scaling: 0.6875))
        #expect(next.entries.map(\.effect) == [.hidKeyMapping(.capsLockToF18)])
    }

    @Test func aRebootThatClearedTheMappingJustDropsTheEntry() async throws {
        let (effects, backend, url) = make()
        try await effects.hold(.hidKeyMapping(.capsLockToF18), owner: "input")
        backend.world.withLock { $0.hid = []; $0.writes = 0 }
        let next = SystemEffects(journalURL: url, backend: backend, build: "42")
        let reports = await next.reconcileAtBoot { _ in false }
        #expect(reports.map(\.decision) == [.forget])
        #expect(backend.world.withLock { $0.writes } == 0)
        #expect(next.entries.isEmpty)
    }

    @Test func unreadableStateLeavesTheEntryForLater() async throws {
        let (effects, backend, url) = make()
        try await effects.hold(.hidKeyMapping(.capsLockToF18), owner: "input")
        backend.world.withLock { $0.hidReadable = false }
        let next = SystemEffects(journalURL: url, backend: backend, build: "42")
        let reports = await next.reconcileAtBoot { _ in false }
        #expect(reports.map(\.decision) == [.leave])
        #expect(next.entries.count == 1)
    }

    @Test func pointerIsRestoredOnlyWhileItIsStillRigsChange() async throws {
        let (effects, backend, _) = make()
        try await effects.hold(.pointerLinear, owner: "input")
        #expect(backend.world.withLock { $0.pointer.linear } == true)
        // The user turned it off themselves in the meantime.
        backend.world.withLock { $0.pointer = PointerSettings(linear: false, scaling: 1.5) }
        await effects.release(.pointerLinear, owner: "input")
        #expect(backend.world.withLock { $0.pointer } == PointerSettings(linear: false, scaling: 1.5))
        #expect(effects.entries.isEmpty)
    }

    @Test func pointerAlreadyLinearByChoiceIsNotJournaled() async throws {
        let (effects, backend, _) = make()
        backend.world.withLock { $0.pointer = PointerSettings(linear: true, scaling: -1) }
        try await effects.hold(.pointerLinear, owner: "input")
        #expect(effects.entries.isEmpty)
        await effects.release(.pointerLinear, owner: "input")
        #expect(backend.world.withLock { $0.pointer.linear } == true)
    }

    @Test func legacyStateMovesIntoTheJournal() async {
        let (effects, backend, _) = make()
        backend.world.withLock { $0.hid = [user, .capsLockToF18]; $0.pointer = PointerSettings(linear: true, scaling: -1) }
        await effects.migrateLegacy(hyperkeyFlagWasSet: true, savedMouseScaling: 0.5, owner: "input")
        #expect(Set(effects.entries.map(\.effect)) == [.hidKeyMapping(.capsLockToF18), .pointerLinear])
        let reports = await effects.reconcileAtBoot { _ in false }
        #expect(reports.allSatisfy { $0.decision == .revert && $0.succeeded })
        let world = backend.world.withLock { $0 }
        #expect(world.hid == [user])
        #expect(world.pointer == PointerSettings(linear: false, scaling: 0.5))
    }

    @Test func aStaleLegacyFlagAdoptsNothing() async {
        let (effects, backend, _) = make()
        backend.world.withLock { $0.hid = [] }
        await effects.migrateLegacy(hyperkeyFlagWasSet: true, savedMouseScaling: nil, owner: "input")
        #expect(effects.entries.isEmpty)
    }
}
