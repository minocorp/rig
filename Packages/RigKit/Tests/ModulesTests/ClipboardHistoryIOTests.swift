import Foundation
import Testing
@testable import Clipboard

/// History file handling (§7, C5): compact JSON, `.bak` before an unreadable file is
/// replaced, and items that do not decode are skipped instead of losing everything.
struct ClipboardHistoryIOTests {
    private func makeIO() throws -> (ClipboardHistoryIO, ClipboardPaths) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("rig-clip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let paths = ClipboardPaths(baseDirectory: base)
        return (ClipboardHistoryIO(paths: paths), paths)
    }

    private func item(_ text: String) -> ClipboardItem {
        ClipboardItem(
            kind: .text,
            contentHash: ClipboardHash.fnv1a64Hex("text:" + text),
            text: text,
            copiedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    @Test func missingFileLoadsAsMissing() async throws {
        let (io, _) = try makeIO()
        #expect(await io.load() == .missing)
    }

    @Test func savesCompactJSONAndLoadsItBack() async throws {
        let (io, paths) = try makeIO()
        let items = [item("one"), item("two\nlines")]
        try await io.save(items)
        let data = try Data(contentsOf: paths.historyFileURL)
        #expect(!data.contains(UInt8(ascii: "\n")))
        #expect(await io.load() == .loaded(items, dropped: 0, backup: nil))
    }

    @Test func readsPrettyPrintedHistoryFromEarlierVersions() async throws {
        let (io, paths) = try makeIO()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        let legacy = item("legacy")
        try encoder.encode([legacy]).write(to: paths.historyFileURL)
        #expect(await io.load() == .loaded([legacy], dropped: 0, backup: nil))
    }

    @Test func corruptHistoryIsBackedUpBeforeAnythingIsWritten() async throws {
        let (io, paths) = try makeIO()
        let garbage = Data("{ not a list".utf8)
        try garbage.write(to: paths.historyFileURL)

        let result = await io.load()
        guard case .corrupt(let backup?, _) = result else {
            Issue.record("expected a corrupt result with a backup, got \(result)")
            return
        }
        #expect(try Data(contentsOf: backup) == garbage)
        #expect(backup.lastPathComponent == "history.json.bak")

        // Saving afterwards replaces history.json but leaves the backup alone.
        try await io.save([item("new")])
        #expect(try Data(contentsOf: backup) == garbage)
    }

    @Test func aSecondCorruptionKeepsTheFirstBackup() async throws {
        let (io, paths) = try makeIO()
        try Data("first".utf8).write(to: paths.historyFileURL)
        _ = await io.load()
        try Data("second".utf8).write(to: paths.historyFileURL)
        guard case .corrupt(let backup?, _) = await io.load() else {
            Issue.record("expected a backup")
            return
        }
        #expect(backup.lastPathComponent != "history.json.bak")
        #expect(try Data(contentsOf: backup) == Data("second".utf8))
        #expect(try Data(contentsOf: paths.historyFileURL.appendingPathExtension("bak")) == Data("first".utf8))
    }

    @Test func undecodableItemsAreSkippedAndTheFileIsBackedUp() async throws {
        let (io, paths) = try makeIO()
        let keep = item("keep")
        let good = try ClipboardHistoryIO.encodeHistory([keep])
        let goodObject = String(decoding: good, as: UTF8.self).dropFirst().dropLast()
        let mixed = "[\(goodObject),{\"kind\":\"hologram\"},42]"
        try Data(mixed.utf8).write(to: paths.historyFileURL)

        guard case .loaded(let items, let dropped, let backup?) = await io.load() else {
            Issue.record("expected a partial load with a backup")
            return
        }
        #expect(items == [keep])
        #expect(dropped == 2)
        #expect(try Data(contentsOf: backup) == Data(mixed.utf8))
    }

    @Test func orphanedBlobsArePrunedOnlyAfterACleanLoad() async throws {
        let (io, paths) = try makeIO()
        let kept = try await io.writeBlob(Data([1, 2, 3]))
        let orphan = try await io.writeBlob(Data([4, 5, 6]))
        var image = ClipboardItem(kind: .image, contentHash: "h", imageBlobFilename: kept)
        image.imageByteCount = nil
        try await io.save([image])

        guard case .loaded(let items, 0, nil) = await io.load() else {
            Issue.record("expected a clean load")
            return
        }
        // The size of an item saved without one is filled in from its file.
        #expect(items.first?.imageByteCount == 3)
        let blobs = try FileManager.default.contentsOfDirectory(atPath: paths.blobsDirectory.path)
        #expect(blobs == [kept])
        #expect(!blobs.contains(orphan))
    }

    @Test func blobNamesCannotEscapeTheBlobsFolder() async throws {
        let (io, paths) = try makeIO()
        let outside = paths.baseDirectory.appendingPathComponent("keep.txt")
        try Data("x".utf8).write(to: outside)
        await io.deleteBlobs(["../keep.txt"])
        #expect(FileManager.default.fileExists(atPath: outside.path))
    }
}
