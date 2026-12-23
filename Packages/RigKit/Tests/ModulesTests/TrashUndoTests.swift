import Foundation
import Testing
@testable import AppUninstaller

struct TrashUndoTests {
    private let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("rig-undo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("trash"), withIntermediateDirectories: true)
    }

    /// An item already in the stand-in Trash; nothing here touches the real one.
    private func trashed(_ name: String, from folder: String = "Library/Caches") throws -> TrashedItem {
        let inTrash = root.appendingPathComponent("trash/\(name)")
        try Data(name.utf8).write(to: inTrash)
        return TrashedItem(original: root.appendingPathComponent("\(folder)/\(name)"), inTrash: inTrash)
    }

    private func text(_ url: URL) -> String? {
        try? String(contentsOf: url, encoding: .utf8)
    }

    @Test func putsItemsBackEvenIfTheirFolderIsGone() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let items = [try trashed("a"), try trashed("b", from: "Library/Logs/Deep")]
        #expect(AppLeftoverScanner.putBack(items).isEmpty)
        #expect(text(items[0].original) == "a")
        #expect(text(items[1].original) == "b")
        #expect(text(items[0].inTrash) == nil)
    }

    @Test func neverReplacesSomethingNew() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let item = try trashed("a")
        try FileManager.default.createDirectory(at: item.original.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("new".utf8).write(to: item.original)
        #expect(AppLeftoverScanner.putBack([item]) == [item])
        #expect(text(item.original) == "new")
        #expect(text(item.inTrash) == "a")
    }

    @Test func oneFailureDoesNotStopTheRest() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let gone = TrashedItem(original: root.appendingPathComponent("x"), inTrash: root.appendingPathComponent("trash/x"))
        let item = try trashed("a")
        #expect(AppLeftoverScanner.putBack([gone, item]) == [gone])
        #expect(text(item.original) == "a")
    }
}

struct UserDataWarningTests {
    /// The warning must not depend on the translated category name.
    @Test func everyListedDirectoryIsScanned() {
        let scanned = Set(AppLeftoverScanner.allLocations.map(\.relativeDirectory))
        #expect(AppLeftoverScanner.userDataDirectories.isSubset(of: scanned))
    }
}
