import AppKit
import ApplicationServices
@preconcurrency import Carbon
import CoreGraphics
import CoreKit
import Foundation

// Pure decisions for the Tweaks module, kept apart from AppKit state so they can be tested.

// MARK: - Quit when the last window closes (M1, §8)

/// What Rig knows about an app's windows when one of them was just destroyed.
struct LastWindowEvidence: Sendable, Equatable {
    /// Windows Accessibility lists for the app, or nil when the query failed.
    var accessibilityWindows: Int?
    /// Normal windows the window server lists for the pid on any Space, including
    /// full-screen Spaces, or nil when the list could not be read.
    var windowServerWindows: Int?
}

enum LastWindowPolicy {
    /// Quits only on positive evidence: Accessibility answered and lists no window, and
    /// the window server has no normal window of the app on another Space either.
    static func shouldQuit(_ evidence: LastWindowEvidence) -> Bool {
        evidence.accessibilityWindows == 0 && evidence.windowServerWindows == 0
    }

    /// Window subroles that count as the app still having a window. A window whose
    /// subrole cannot be read counts too.
    static let windowSubroles: Set<String> = [
        kAXStandardWindowSubrole as String,
        kAXDialogSubrole as String,
        kAXSystemDialogSubrole as String
    ]

    static func countsAsWindow(role: AXRead<String>, subrole: AXRead<String>) -> Bool {
        if case .value(let role) = role, role != (kAXWindowRole as String) {
            return false
        }
        switch subrole {
        case .value(let subrole): return windowSubroles.contains(subrole)
        case .failed: return true
        }
    }

    /// Counts the pid's normal windows in a `CGWindowListCopyWindowInfo(.optionAll)` list:
    /// layer 0, not fully transparent, and bigger than a sliver.
    static func normalWindowCount(in list: [[String: Any]], pid: pid_t) -> Int {
        list.reduce(0) { count, window in
            guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0 else { return count }
            if let alpha = (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha <= 0 {
                return count
            }
            if let bounds = window[kCGWindowBounds as String] as? [String: Any],
               let width = (bounds["Width"] as? NSNumber)?.doubleValue,
               let height = (bounds["Height"] as? NSNumber)?.doubleValue,
               width < 40 || height < 40 {
                return count
            }
            return count + 1
        }
    }

    /// Reads both sources on the module's AX queue.
    static func gather(pid: pid_t, session: AXSession) -> LastWindowEvidence {
        let accessibility: Int? = session.windows(pid).value.map { windows in
            windows.filter { window in
                countsAsWindow(
                    role: session.string(window, kAXRoleAttribute),
                    subrole: session.string(window, kAXSubroleAttribute)
                )
            }.count
        }
        let serverList = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        return LastWindowEvidence(
            accessibilityWindows: accessibility,
            windowServerWindows: serverList.map { normalWindowCount(in: $0, pid: pid) }
        )
    }
}

// MARK: - Finder key remaps (M8, §4, §8)

/// Whether Finder's focused element takes text, kept up to date from an AX observer on
/// the module's AX queue. The tap handler only reads it; `unknown` passes keys through.
enum FinderEditState: Sendable, Equatable {
    case unknown
    case editing
    case notEditing

    static let textRoles: Set<String> = [
        kAXTextFieldRole as String,
        kAXTextAreaRole as String,
        kAXComboBoxRole as String,
        "AXSearchField"
    ]

    /// From reading the focused element and then its role. Finder answering that nothing
    /// has focus is not editing; any other failure is unknown.
    init(focusError: AXError?, role: AXRead<String>?) {
        if let focusError {
            self = focusError == .noValue ? .notEditing : .unknown
            return
        }
        switch role {
        case .value(let role): self = Self.textRoles.contains(role) ? .editing : .notEditing
        case .failed, .none: self = .unknown
        }
    }
}

struct FinderTweakSettings: Sendable, Equatable {
    var cutMove = true
    var returnOpens = false
    var deleteToTrash = false
    var copyPath = false

    var anyEnabled: Bool { cutMove || returnOpens || deleteToTrash || copyPath }
}

enum FinderKeyAction: Sendable, Equatable {
    case passThrough
    /// ⌘C or Esc anywhere cancels a pending cut; the key itself passes.
    case cancelPendingCut
    case cut
    case pasteMove
    case open
    case moveToTrash
    case copyPath
}

enum FinderKeyRemap {
    static let modifierMask: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]

    static func action(
        keyCode: UInt32,
        flags: CGEventFlags,
        finderIsFrontmost: Bool,
        edit: FinderEditState,
        settings: FinderTweakSettings,
        pendingCut: Bool
    ) -> FinderKeyAction {
        let mods = flags.intersection(modifierMask)
        if (keyCode == UInt32(kVK_ANSI_C) && mods == .maskCommand) || keyCode == UInt32(kVK_Escape) {
            return pendingCut ? .cancelPendingCut : .passThrough
        }
        guard finderIsFrontmost else { return .passThrough }

        let action: FinderKeyAction
        if settings.cutMove && keyCode == UInt32(kVK_ANSI_X) && mods == .maskCommand {
            action = .cut
        } else if settings.cutMove && pendingCut && keyCode == UInt32(kVK_ANSI_V) && mods == .maskCommand {
            action = .pasteMove
        } else if settings.returnOpens && keyCode == UInt32(kVK_Return) && mods.isEmpty {
            action = .open
        } else if settings.deleteToTrash && keyCode == UInt32(kVK_Delete) && mods.isEmpty {
            action = .moveToTrash
        } else if settings.copyPath && keyCode == UInt32(kVK_ANSI_C) && mods == [.maskCommand, .maskShift] {
            action = .copyPath
        } else {
            return .passThrough
        }
        // Renaming a file or typing in the search field, or not knowing: the key is the
        // user's text, not a Finder command.
        guard edit == .notEditing else { return .passThrough }
        return action
    }
}

// MARK: - Eject (M3, §8)

/// One mounted volume, as seen by FileManager and DiskArbitration.
struct VolumeCandidate: Sendable, Equatable {
    var url: URL
    var name: String
    var isRootFileSystem: Bool
    var isEjectable: Bool
    var isRemovable: Bool
    var isLocal: Bool
    /// From DiskArbitration; nil when it could not describe the volume.
    var isDiskImage: Bool?
    /// The BSD name of the whole disk, such as `disk4`, to eject each disk once.
    var wholeDisk: String?
}

enum EjectPlan {
    /// Physical disks to eject: ejectable or removable, local, and known not to be a disk
    /// image. Network shares and mounted disk images stay; one volume per disk is enough,
    /// because ejecting it unmounts the disk's other volumes too.
    static func targets(_ volumes: [VolumeCandidate]) -> [VolumeCandidate] {
        var seenDisks = Set<String>()
        var result: [VolumeCandidate] = []
        for volume in volumes {
            guard !volume.isRootFileSystem,
                  volume.isEjectable || volume.isRemovable,
                  volume.isLocal,
                  volume.isDiskImage == false else { continue }
            if let disk = volume.wholeDisk {
                guard seenDisks.insert(disk).inserted else { continue }
            }
            result.append(volume)
        }
        return result
    }

    /// DiskArbitration describes a mounted disk image with the model "Disk Image" and the
    /// protocol "Virtual Interface" (checked on 27.3).
    static func isDiskImage(model: String?, deviceProtocol: String?) -> Bool? {
        guard model != nil || deviceProtocol != nil else { return nil }
        if let model, model.localizedCaseInsensitiveContains("disk image") { return true }
        if let deviceProtocol, deviceProtocol == "Virtual Interface" || deviceProtocol.localizedCaseInsensitiveContains("disk image") {
            return true
        }
        return false
    }
}

// MARK: - Empty Trash (M2, §8)

enum TrashEmptyResult: Sendable, Equatable {
    /// The Trash could not be listed, usually for lack of Full Disk Access.
    case unreadable
    case alreadyEmpty
    case emptied(removed: Int, failed: Int)
}

enum TrashEmptier {
    /// Removes everything in `trashURL`. Runs on the module's work queue; a Trash that
    /// cannot be read is reported, never mistaken for an empty one.
    static func empty(_ trashURL: URL, fileManager: FileManager = .default) -> TrashEmptyResult {
        let items: [URL]
        do {
            items = try fileManager.contentsOfDirectory(at: trashURL, includingPropertiesForKeys: nil, options: [])
                .filter { $0.lastPathComponent != ".DS_Store" }
        } catch {
            return .unreadable
        }
        guard !items.isEmpty else { return .alreadyEmpty }
        var removed = 0
        var failed = 0
        for item in items {
            do {
                try fileManager.removeItem(at: item)
                removed += 1
            } catch {
                failed += 1
            }
        }
        return .emptied(removed: removed, failed: failed)
    }
}
