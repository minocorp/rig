import ApplicationServices
import Carbon
import CoreGraphics
import CoreKit
import Foundation
import Testing
@testable import MacOSTweaks

struct LastWindowPolicyTests {
    @Test func quitsOnlyOnPositiveEvidence() {
        #expect(LastWindowPolicy.shouldQuit(LastWindowEvidence(accessibilityWindows: 0, windowServerWindows: 0)))
        // M1: a failed AX query is not "no windows".
        #expect(!LastWindowPolicy.shouldQuit(LastWindowEvidence(accessibilityWindows: nil, windowServerWindows: 0)))
        // A window on another Space or in full screen.
        #expect(!LastWindowPolicy.shouldQuit(LastWindowEvidence(accessibilityWindows: 0, windowServerWindows: 1)))
        #expect(!LastWindowPolicy.shouldQuit(LastWindowEvidence(accessibilityWindows: 0, windowServerWindows: nil)))
        #expect(!LastWindowPolicy.shouldQuit(LastWindowEvidence(accessibilityWindows: 1, windowServerWindows: 0)))
    }

    @Test func dialogsAndUnreadableWindowsCount() {
        let window = AXRead<String>.value(kAXWindowRole as String)
        #expect(LastWindowPolicy.countsAsWindow(role: window, subrole: .value(kAXStandardWindowSubrole as String)))
        #expect(LastWindowPolicy.countsAsWindow(role: window, subrole: .value(kAXDialogSubrole as String)))
        #expect(LastWindowPolicy.countsAsWindow(role: window, subrole: .failed(.cannotComplete)))
        #expect(LastWindowPolicy.countsAsWindow(role: .failed(.cannotComplete), subrole: .failed(.cannotComplete)))
        #expect(!LastWindowPolicy.countsAsWindow(role: window, subrole: .value(kAXFloatingWindowSubrole as String)))
        #expect(!LastWindowPolicy.countsAsWindow(role: .value(kAXSheetRole as String), subrole: .value(kAXStandardWindowSubrole as String)))
    }

    @Test func countsNormalWindowServerWindowsOfThePID() {
        func window(pid: Int32, layer: Int = 0, alpha: Double? = 1, size: Double? = 500) -> [String: Any] {
            var info: [String: Any] = [
                kCGWindowOwnerPID as String: NSNumber(value: pid),
                kCGWindowLayer as String: NSNumber(value: layer)
            ]
            if let alpha { info[kCGWindowAlpha as String] = NSNumber(value: alpha) }
            if let size { info[kCGWindowBounds as String] = ["X": 0, "Y": 0, "Width": size, "Height": size] }
            return info
        }
        let list = [
            window(pid: 42),
            window(pid: 42, alpha: nil, size: nil),
            window(pid: 42, layer: 25),
            window(pid: 42, alpha: 0),
            window(pid: 42, size: 10),
            window(pid: 7)
        ]
        #expect(LastWindowPolicy.normalWindowCount(in: list, pid: 42) == 2)
        #expect(LastWindowPolicy.normalWindowCount(in: [], pid: 42) == 0)
    }
}

struct FinderRemapTests {
    private let all = FinderTweakSettings(cutMove: true, returnOpens: true, deleteToTrash: true, copyPath: true)

    private func action(
        _ key: Int,
        _ flags: CGEventFlags = [],
        finder: Bool = true,
        edit: FinderEditState = .notEditing,
        pendingCut: Bool = false
    ) -> FinderKeyAction {
        FinderKeyRemap.action(
            keyCode: UInt32(key),
            flags: flags,
            finderIsFrontmost: finder,
            edit: edit,
            settings: all,
            pendingCut: pendingCut
        )
    }

    @Test func remapsWhenFinderIsNotEditing() {
        #expect(action(kVK_ANSI_X, .maskCommand) == .cut)
        #expect(action(kVK_ANSI_V, .maskCommand, pendingCut: true) == .pasteMove)
        #expect(action(kVK_Return) == .open)
        #expect(action(kVK_Delete) == .moveToTrash)
        #expect(action(kVK_ANSI_C, [.maskCommand, .maskShift]) == .copyPath)
    }

    @Test func textAndUnknownStatePassKeysThrough() {
        // M8: renaming a file, or Rig not knowing, must never become ⌘O or ⌘⌫.
        for state in [FinderEditState.editing, .unknown] {
            #expect(action(kVK_Return, edit: state) == .passThrough)
            #expect(action(kVK_Delete, edit: state) == .passThrough)
            #expect(action(kVK_ANSI_X, .maskCommand, edit: state) == .passThrough)
        }
    }

    @Test func otherAppsAndPlainKeysPassThrough() {
        #expect(action(kVK_Return, finder: false) == .passThrough)
        #expect(action(kVK_ANSI_V, .maskCommand) == .passThrough)
        #expect(action(kVK_Return, .maskShift) == .passThrough)
        #expect(action(kVK_ANSI_A) == .passThrough)
    }

    @Test func copyOrEscapeCancelsAPendingCutAnywhere() {
        #expect(action(kVK_ANSI_C, .maskCommand, finder: false, pendingCut: true) == .cancelPendingCut)
        #expect(action(kVK_Escape, edit: .editing, pendingCut: true) == .cancelPendingCut)
        #expect(action(kVK_Escape) == .passThrough)
    }

    @Test func disabledRemapsPassThrough() {
        let none = FinderTweakSettings(cutMove: false, returnOpens: false, deleteToTrash: false, copyPath: false)
        #expect(!none.anyEnabled)
        let result = FinderKeyRemap.action(
            keyCode: UInt32(kVK_Return), flags: [], finderIsFrontmost: true,
            edit: .notEditing, settings: none, pendingCut: false
        )
        #expect(result == .passThrough)
    }

    @Test func editStateFromTheFocusedElement() {
        #expect(FinderEditState(focusError: nil, role: .value(kAXTextFieldRole as String)) == .editing)
        #expect(FinderEditState(focusError: nil, role: .value("AXSearchField")) == .editing)
        #expect(FinderEditState(focusError: nil, role: .value(kAXOutlineRole as String)) == .notEditing)
        #expect(FinderEditState(focusError: nil, role: .failed(.cannotComplete)) == .unknown)
        #expect(FinderEditState(focusError: nil, role: nil) == .unknown)
        #expect(FinderEditState(focusError: .noValue, role: nil) == .notEditing)
        #expect(FinderEditState(focusError: .cannotComplete, role: nil) == .unknown)
        #expect(FinderEditState(focusError: .apiDisabled, role: nil) == .unknown)
    }
}

struct EjectPlanTests {
    private func volume(
        _ name: String,
        root: Bool = false,
        ejectable: Bool = true,
        removable: Bool = true,
        local: Bool = true,
        image: Bool? = false,
        disk: String? = nil
    ) -> VolumeCandidate {
        VolumeCandidate(
            url: URL(fileURLWithPath: "/Volumes/\(name)"),
            name: name,
            isRootFileSystem: root,
            isEjectable: ejectable,
            isRemovable: removable,
            isLocal: local,
            isDiskImage: image,
            wholeDisk: disk
        )
    }

    @Test func ejectsOnlyLocalPhysicalDisks() {
        let targets = EjectPlan.targets([
            volume("Macintosh HD", root: true),
            volume("Installer", image: true),
            volume("Unknown", image: nil),
            volume("Share", local: false),
            volume("Internal", ejectable: false, removable: false),
            volume("USB", disk: "disk4"),
            volume("Card", ejectable: false, removable: true, disk: "disk5")
        ])
        #expect(targets.map(\.name) == ["USB", "Card"])
    }

    @Test func ejectsEachDiskOnce() {
        let targets = EjectPlan.targets([
            volume("Part 1", disk: "disk6"),
            volume("Part 2", disk: "disk6"),
            volume("Other", disk: "disk7")
        ])
        #expect(targets.map(\.name) == ["Part 1", "Other"])
    }

    @Test func recognizesDiskImages() {
        #expect(EjectPlan.isDiskImage(model: "Disk Image", deviceProtocol: "Virtual Interface") == true)
        #expect(EjectPlan.isDiskImage(model: nil, deviceProtocol: "Virtual Interface") == true)
        #expect(EjectPlan.isDiskImage(model: "APPLE SSD AP1024Z", deviceProtocol: "Apple Fabric") == false)
        #expect(EjectPlan.isDiskImage(model: "Extreme SSD", deviceProtocol: "USB") == false)
        #expect(EjectPlan.isDiskImage(model: nil, deviceProtocol: nil) == nil)
    }
}

struct TrashEmptierTests {
    private func makeFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("RigTrashEmptierTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func unreadableTrashIsNotEmpty() {
        // M2: a Trash Rig cannot list must not be reported as empty.
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("RigTrashEmptierTests-missing-\(UUID().uuidString)", isDirectory: true)
        #expect(TrashEmptier.empty(missing) == .unreadable)
    }

    @Test func emptiesEverythingButDSStore() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fm = FileManager.default
        try Data("x".utf8).write(to: folder.appendingPathComponent("a.txt"))
        try fm.createDirectory(at: folder.appendingPathComponent("Old.app/Contents"), withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent(".DS_Store"))

        #expect(TrashEmptier.empty(folder) == .emptied(removed: 2, failed: 0))
        let left = try fm.contentsOfDirectory(atPath: folder.path)
        #expect(left == [".DS_Store"])
        #expect(TrashEmptier.empty(folder) == .alreadyEmpty)
    }
}

struct MacOSTweaksConfigTests {
    @Test func sanitizesHoldDurationAndApps() {
        var config = MacOSTweaksConfig()
        config.cmdQHoldDuration = .nan
        config.quitOnLastWindowBundleIDs = ["com.a", "", "com.b", "com.a"]
        let clean = config.sanitized()
        #expect(clean.cmdQHoldDuration == 0.8)
        #expect(clean.quitOnLastWindowBundleIDs == ["com.a", "com.b"])

        config.cmdQHoldDuration = 9
        #expect(config.sanitized().cmdQHoldDuration == 1.5)
        config.cmdQHoldDuration = 0.1
        #expect(config.sanitized().cmdQHoldDuration == 0.5)
    }

    @Test func oldFilesKeepTheirKeys() throws {
        let json = #"{"cmdQGuardMode": "doubleTap", "finderReturnOpensEnabled": true, "hideDesktopIcons": "yes"}"#
        let config = try JSONDecoder().decode(MacOSTweaksConfig.self, from: Data(json.utf8))
        #expect(config.cmdQGuardMode == .doubleTap)
        #expect(config.finderReturnOpensEnabled)
        #expect(config.cmdQGuardEnabled)
        #expect(!config.hideDesktopIcons)
        #expect(config.finderSettings == FinderTweakSettings(cutMove: true, returnOpens: true, deleteToTrash: false, copyPath: false))
    }
}
