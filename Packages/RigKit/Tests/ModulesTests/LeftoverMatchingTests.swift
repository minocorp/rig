import Foundation
import Testing
@testable import AppUninstaller

struct LeftoverMatcherTests {
    private func match(_ entry: String, _ id: String = "com.foo.Editor", group: Bool = false) -> LeftoverConfidence? {
        LeftoverMatcher.match(entryName: entry, bundleID: id, isGroupContainers: group)
    }

    @Test func exactNamesAreExact() {
        #expect(match("com.foo.Editor") == .exact)
        #expect(match("com.foo.Editor.plist") == .exact)
        #expect(match("com.foo.editor.savedState") == .exact)
        #expect(match("com.foo.Editor.binarycookies") == .exact)
        #expect(match("UBF8T346G9.com.foo.Editor", group: true) == .exact)
    }

    @Test func prefixMatchesAreOnlyEstimated() {
        // M4: these may belong to a sibling app or a shared helper.
        #expect(match("com.foo.Editor.helper") == .estimated)
        #expect(match("com.foo.Editor-ShipIt") == .estimated)
        #expect(match("com.foo.Editor_cache") == .estimated)
        #expect(match("group.com.foo.Editor", group: true) == .estimated)
        #expect(match("UBF8T346G9.com.foo.Editor.shared", group: true) == .estimated)
    }

    @Test func unrelatedNamesDoNotMatch() {
        #expect(match("com.foo.EditorPro") == nil)
        #expect(match("com.foo") == nil)
        #expect(match("UBF8T346G9.com.foo.Editor") == nil)
        #expect(match("a.b", "a.b") == nil)
    }

    @Test func teamIdentifiers() {
        #expect(LeftoverMatcher.isTeamIdentifier("UBF8T346G9"))
        #expect(!LeftoverMatcher.isTeamIdentifier("group"))
        #expect(!LeftoverMatcher.isTeamIdentifier("UBF8T346G9X"))
        #expect(!LeftoverMatcher.isTeamIdentifier("UBF8T346-9"))
    }

    @Test func appNameMatchesWholeNamesOnly() {
        #expect(LeftoverMatcher.matchesAppName(entryName: "Editor", appName: "Editor"))
        #expect(LeftoverMatcher.matchesAppName(entryName: "editor.plist", appName: "Editor"))
        #expect(!LeftoverMatcher.matchesAppName(entryName: "Editor Helper", appName: "Editor"))
    }

    @Test func siblingCandidatesNameTheLongerIDs() {
        #expect(LeftoverMatcher.siblingCandidates(
            entryName: "com.jetbrains.intellij.ce.plist",
            bundleID: "com.jetbrains.intellij"
        ) == ["com.jetbrains.intellij.ce"])
        #expect(LeftoverMatcher.siblingCandidates(
            entryName: "EQHXZ8M8AV.group.com.google.Chrome.canary",
            bundleID: "com.google.Chrome"
        ) == ["com.google.Chrome.canary"])
        #expect(LeftoverMatcher.siblingCandidates(
            entryName: "com.foo.app.helper.extra",
            bundleID: "com.foo.app"
        ) == ["com.foo.app.helper", "com.foo.app.helper.extra"])
        #expect(LeftoverMatcher.siblingCandidates(entryName: "com.foo.app.plist", bundleID: "com.foo.app").isEmpty)
        #expect(LeftoverMatcher.siblingCandidates(entryName: "unrelated", bundleID: "com.foo.app").isEmpty)
    }

    @Test func otherInstallsIgnoreTheTrashAndTheAppItself() {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let trashed = home.appendingPathComponent(".Trash/Editor.app")
        let installed = URL(fileURLWithPath: "/Applications/Editor.app")
        let onVolume = URL(fileURLWithPath: "/Volumes/Work/.Trashes/501/Editor.app")
        let copy = URL(fileURLWithPath: "/Users/Shared/Editor.app")

        #expect(LeftoverMatcher.isInTrash(trashed))
        #expect(LeftoverMatcher.isInTrash(onVolume))
        #expect(!LeftoverMatcher.isInTrash(installed))
        #expect(LeftoverMatcher.otherInstalls([trashed, onVolume, installed], excluding: installed).isEmpty)
        #expect(LeftoverMatcher.otherInstalls([trashed, installed, copy], excluding: installed) == [copy])
        #expect(LeftoverMatcher.otherInstalls([installed], excluding: nil) == [installed])
    }
}

struct SmartDeletePolicyTests {
    @Test func offersOnlyForTheLastCopyOfAKnownApp() {
        #expect(SmartDeletePolicy.shouldOffer(bundleID: "com.foo.Editor", otherInstalls: [], leftoverCount: 3))
        // M5: another copy still uses these files.
        #expect(!SmartDeletePolicy.shouldOffer(
            bundleID: "com.foo.Editor",
            otherInstalls: [URL(fileURLWithPath: "/Applications/Editor.app")],
            leftoverCount: 3
        ))
        #expect(!SmartDeletePolicy.shouldOffer(bundleID: nil, otherInstalls: [], leftoverCount: 3))
        #expect(!SmartDeletePolicy.shouldOffer(bundleID: "", otherInstalls: [], leftoverCount: 3))
        #expect(!SmartDeletePolicy.shouldOffer(bundleID: "com.foo.Editor", otherInstalls: [], leftoverCount: 0))
    }

    @Test func leftoversDefaultToEstimated() {
        let item = LeftoverItem(
            url: URL(fileURLWithPath: "/tmp/x"),
            category: "Caches",
            displayName: "x",
            relativePath: "~/Library/Caches/x",
            sizeBytes: 0
        )
        #expect(item.confidence == .estimated)
        #expect(!item.mayHoldUserData)
    }

    @Test func settingKeepsItsKey() throws {
        let off = try JSONDecoder().decode(AppUninstallerConfig.self, from: Data(#"{"smartDeleteEnabled": false}"#.utf8))
        #expect(!off.smartDeleteEnabled)
        let missing = try JSONDecoder().decode(AppUninstallerConfig.self, from: Data("{}".utf8))
        #expect(missing.smartDeleteEnabled)
        let encoded = try JSONEncoder().encode(off)
        #expect(String(decoding: encoded, as: UTF8.self).contains("smartDeleteEnabled"))
    }
}
