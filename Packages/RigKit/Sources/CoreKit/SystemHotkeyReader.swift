import Foundation
import Carbon

public struct SystemHotkeyConflict: Sendable, Equatable, Identifiable {
    public var id: String { "\(symbolicID)-\(spec.displayString)" }
    public let symbolicID: Int
    public let systemName: String
    public let spec: HotkeySpec

    public init(symbolicID: Int, systemName: String, spec: HotkeySpec) {
        self.symbolicID = symbolicID
        self.systemName = systemName
        self.spec = spec
    }
}

public enum SystemHotkeyReader {
    private static let knownNames: [Int: String] = [
        7: "Move focus to the menu bar",
        8: "Move focus to the Dock",
        9: "Move focus to active or next window",
        10: "Move focus to window toolbar",
        11: "Move focus to floating window",
        12: "Change the way Tab moves focus",
        13: "Turn keyboard access on or off",
        15: "Turn Zoom on or off",
        27: "Move focus to next window in app",
        28: "Save picture of screen as a file",
        29: "Copy picture of screen to clipboard",
        30: "Save picture of selected area as a file",
        31: "Copy picture of selected area to clipboard",
        32: "Mission Control",
        33: "Application Windows",
        36: "Show Desktop",
        52: "Turn Dock Hiding On/Off",
        60: "Select previous input source",
        61: "Select next input source",
        64: "Show Spotlight Search",
        65: "Show Finder Search Window",
        79: "Move left a space",
        81: "Move right a space",
        118: "Switch to Desktop 1",
        119: "Switch to Desktop 2",
        120: "Switch to Desktop 3",
        121: "Switch to Desktop 4",
        160: "Show Launchpad",
        163: "Show Notification Center",
        175: "Turn Do Not Disturb On/Off",
        184: "Screenshot and recording options"
    ]

    public static func loadActiveSystemHotkeys() -> [SystemHotkeyConflict] {
        // Read live cfprefsd preferences so changes in System Settings reflect immediately
        guard let raw = CFPreferencesCopyAppValue(
            "AppleSymbolicHotKeys" as CFString,
            "com.apple.symbolichotkeys" as CFString
        ) as? [String: Any] else {
            return []
        }

        var results: [SystemHotkeyConflict] = []
        for (idStr, value) in raw {
            guard let symbolicID = Int(idStr),
                  let entry = value as? [String: Any],
                  let enabled = entry["enabled"] as? Bool, enabled,
                  let valDict = entry["value"] as? [String: Any],
                  let params = valDict["parameters"] as? [Any],
                  params.count >= 3,
                  let keyCode = (params[1] as? NSNumber)?.uint32Value,
                  let modMask = (params[2] as? NSNumber)?.uint64Value,
                  keyCode != 65535 else {
                continue
            }

            var mods: [String] = []
            if (modMask & (1 << 18)) != 0 { mods.append("control") }
            if (modMask & (1 << 19)) != 0 { mods.append("option") }
            if (modMask & (1 << 17)) != 0 { mods.append("shift") }
            if (modMask & (1 << 20)) != 0 { mods.append("command") }

            let spec = HotkeySpec(keyCode: keyCode, modifiers: mods)
            let name = knownNames[symbolicID] ?? "macOS Shortcut #\(symbolicID)"
            results.append(SystemHotkeyConflict(symbolicID: symbolicID, systemName: name, spec: spec))
        }
        return results.sorted { $0.symbolicID < $1.symbolicID }
    }
}
