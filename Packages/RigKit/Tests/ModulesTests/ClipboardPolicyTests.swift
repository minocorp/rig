import CoreKit
import Foundation
import Testing
@testable import Clipboard

struct ClipboardPolicyTests {
    private func image(_ bytes: Int, pinned: Bool = false, at minute: Int = 0) -> ClipboardItem {
        ClipboardItem(
            kind: .image,
            contentHash: UUID().uuidString,
            imageBlobFilename: "\(UUID().uuidString).png",
            imageWidth: 10,
            imageHeight: 10,
            imageByteCount: bytes,
            copiedAt: Date(timeIntervalSince1970: TimeInterval(minute * 60)),
            isPinned: pinned
        )
    }

    private func text(_ value: String, pinned: Bool = false) -> ClipboardItem {
        ClipboardItem(kind: .text, contentHash: ClipboardHash.fnv1a64Hex("text:" + value), text: value, isPinned: pinned)
    }

    // MARK: Budgets (§9, C3)

    @Test func textOverOneMebibyteIsNotAdmitted() {
        #expect(ClipboardBudget.admitsText(byteCount: 1 << 20))
        #expect(!ClipboardBudget.admitsText(byteCount: (1 << 20) + 1))
    }

    @Test func imagePixelAndByteLimits() {
        #expect(ClipboardBudget.admitsImage(width: 8000, height: 5000))
        #expect(!ClipboardBudget.admitsImage(width: 8001, height: 5000))
        #expect(!ClipboardBudget.admitsImage(width: 0, height: 100))
        #expect(!ClipboardBudget.admitsImage(width: Int.max, height: 2))
        #expect(ClipboardBudget.admitsImage(byteCount: 50 << 20))
        #expect(!ClipboardBudget.admitsImage(byteCount: (50 << 20) + 1))
    }

    @Test func trimKeepsPinnedAndNewestUnpinned() {
        let items = [text("a"), text("p", pinned: true), text("b"), text("c")]
        let result = ClipboardBudget.trim(items, maxUnpinned: 2)
        #expect(result.kept.map(\.text) == ["a", "p", "b"])
        #expect(result.removed.map(\.text) == ["c"])
        #expect(!result.pinnedImagesOverBudget)
    }

    @Test func trimDropsOldestUnpinnedImagesOverTheByteBudget() {
        let newest = image(40)
        let pinned = image(30, pinned: true)
        let middle = image(20)
        let oldest = image(20)
        let result = ClipboardBudget.trim([newest, pinned, middle, oldest], maxUnpinned: 100, maxImageBytes: 80)
        // 110 bytes stored: the oldest unpinned image goes first, then the next.
        #expect(result.kept.map(\.id) == [newest.id, pinned.id])
        #expect(Set(result.removed.map(\.id)) == [middle.id, oldest.id])
        #expect(!result.pinnedImagesOverBudget)
    }

    @Test func pinnedImagesAloneOverBudgetAreKeptAndFlagged() {
        let pinnedA = image(60, pinned: true)
        let pinnedB = image(60, pinned: true)
        let fresh = image(10)
        let result = ClipboardBudget.trim([fresh, pinnedA, pinnedB], maxUnpinned: 100, maxImageBytes: 100)
        #expect(result.kept.map(\.id) == [pinnedA.id, pinnedB.id])
        #expect(result.removed.map(\.id) == [fresh.id])
        #expect(result.pinnedImagesOverBudget)
    }

    @Test func textDoesNotCountTowardTheImageBudget() {
        let result = ClipboardBudget.trim([text(String(repeating: "x", count: 200))], maxUnpinned: 10, maxImageBytes: 1)
        #expect(result.removed.isEmpty)
    }

    // MARK: Read failures (C2)

    @Test func classifiesPasteboardReads() {
        #expect(PasteboardCaptureOutcome.classify(typesListed: false, offersSupportedType: false, readSomething: false) == .unreadable)
        #expect(PasteboardCaptureOutcome.classify(typesListed: true, offersSupportedType: true, readSomething: false) == .unreadable)
        #expect(PasteboardCaptureOutcome.classify(typesListed: true, offersSupportedType: false, readSomething: false) == .ignored)
        #expect(PasteboardCaptureOutcome.classify(typesListed: true, offersSupportedType: true, readSomething: true) == .recorded)
    }

    @Test func readHealthDegradesAfterConsecutiveFailuresAndRecovers() {
        var health = PasteboardReadHealth()
        health.record(.unreadable)
        health.record(.ignored)
        health.record(.unreadable)
        #expect(!health.isDegraded)
        health.record(.tooLarge)
        health.record(.unreadable)
        #expect(health.isDegraded)
        #expect(health.consecutiveFailures == 3)
        health.record(.recorded)
        #expect(!health.isDegraded)
        #expect(health.totalFailures == 3)
    }

    // MARK: Auto-paste target (C10)

    @Test func pastesOnlyWhenTheTargetIsFrontmost() {
        let min = Duration.milliseconds(95)
        #expect(AutoPastePolicy.step(targetPID: 42, frontmostPID: 42, targetTerminated: false, elapsed: .milliseconds(100), minimumDelay: min) == .paste)
        #expect(AutoPastePolicy.step(targetPID: 42, frontmostPID: 42, targetTerminated: false, elapsed: .milliseconds(20), minimumDelay: min) == .wait)
        #expect(AutoPastePolicy.step(targetPID: 42, frontmostPID: 7, targetTerminated: false, elapsed: .milliseconds(300), minimumDelay: min) == .wait)
        #expect(AutoPastePolicy.step(targetPID: 42, frontmostPID: 7, targetTerminated: false, elapsed: .seconds(1), minimumDelay: min) == .giveUp)
        #expect(AutoPastePolicy.step(targetPID: 42, frontmostPID: nil, targetTerminated: false, elapsed: .seconds(1), minimumDelay: min) == .giveUp)
        #expect(AutoPastePolicy.step(targetPID: 42, frontmostPID: 42, targetTerminated: true, elapsed: .milliseconds(100), minimumDelay: min) == .giveUp)
    }

    // MARK: Hash and config

    @Test func hashMatchesTheFormatEarlierVersionsStored() {
        #expect(ClipboardHash.fnv1a64Hex("") == "cbf29ce484222325")
        #expect(ClipboardHash.fnv1a64Hex("a") == "af63dc4c8601ec8c")
        #expect(ClipboardHash.fnv1a64Hex(data: Data("a".utf8)) == "af63dc4c8601ec8c")
    }

    @Test func configIsClampedAndDecodedLeniently() throws {
        #expect(ClipboardConfig(maxHistoryCount: 5).sanitized().maxHistoryCount == 10)
        #expect(ClipboardConfig(maxHistoryCount: 100_000).sanitized().maxHistoryCount == 1000)
        #expect(ClipboardConfig(maxHistoryCount: 500).sanitized().maxHistoryCount == 500)

        let stored: [String: JSONValue] = ["maxHistoryCount": .string("lots"), "autoPasteEnabled": .bool(false)]
        let decoded = LenientConfigDecoder.decode(ClipboardConfig.self, from: stored, default: ClipboardConfig())
        #expect(decoded.maxHistoryCount == 200)
        #expect(decoded.autoPasteEnabled == false)
        #expect(decoded.excludedBundleIDs == ClipboardConfig.defaultExcludedBundleIDs)
    }
}
