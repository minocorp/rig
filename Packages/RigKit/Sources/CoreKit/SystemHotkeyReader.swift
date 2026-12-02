import Foundation
import CoreGraphics

public struct SystemHotkeyConflict: Sendable, Equatable {
    public let systemName: String
    public let spec: HotkeySpec
}

public enum SystemHotkeyReader {
    private static let knownNames: [String: String] = [
        "32": "Mission Control",
        "33": "Application Windows",
        "36": "Show Desktop",
        "60": "Select Previous Input Source",
        "61": "Select Next Input Source",
        "64": "Spotlight Search",
        "65": "Finder Search Window",
        "28": "Save Picture of Screen",
        "29": "Copy Picture of Screen",
        "30": "Save Picture of Selected Area",
        "31": "Copy Picture of Selected Area",
        "184": "Screenshot and Recording Options",
        "79": "Move Left a Space",
        "81": "Move Right a Space"
    ]

    public static func loadActiveSystemHotkeys() -> [SystemHotkeyConflict] {
        let path = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Preferences/com.apple.symbolichotkeys.plist")
        guard let dict = NSDictionary(contentsOfFile: path),
              let hotkeys = dict["AppleSymbolicHotKeys"] as? [String: Any] else {
            return []
        }

        var results: [SystemHotkeyConflict] = []
        for (id, rawEntry) in hotkeys {
            guard let entry = rawEntry as? [String: Any],
                  let enabled = entry["enabled"] as? Bool, enabled,
                  let value = entry["value"] as? [String: Any],
                  let params = value["parameters"] as? [Any],
                  params.count >= 3,
                  let keyCodeNum = params[1] as? NSNumber,
                  let modNum = params[2] as? NSNumber else {
                continue
            }

            let keyCode = keyCodeNum.uint32Value
            if keyCode == 65535 { continue }

            let rawMod = modNum.uint64Value
            var mods: [String] = []
            if (rawMod & CGEventFlags.maskControl.rawValue) != 0 { mods.append("control") }
            if (rawMod & CGEventFlags.maskAlternate.rawValue) != 0 { mods.append("option") }
            if (rawMod & CGEventFlags.maskShift.rawValue) != 0 { mods.append("shift") }
            if (rawMod & CGEventFlags.maskCommand.rawValue) != 0 { mods.append("command") }

            let name = knownNames[id] ?? "macOS Shortcut #\(id)"
            results.append(SystemHotkeyConflict(systemName: name, spec: HotkeySpec(keyCode: keyCode, modifiers: mods)))
        }
        return results
    }
}
