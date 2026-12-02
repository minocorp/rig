import Foundation
import Carbon

public enum JSONValue: Codable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? container.decode(Double.self) {
            self = .number(n)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let a = try? container.decode([JSONValue].self) {
            self = .array(a)
        } else if let o = try? container.decode([String: JSONValue].self) {
            self = .object(o)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let v): try container.encode(v)
        case .number(let v): try container.encode(v)
        case .bool(let v): try container.encode(v)
        case .array(let v): try container.encode(v)
        case .object(let v): try container.encode(v)
        case .null: try container.encodeNil()
        }
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var doubleValue: Double? {
        if case .number(let n) = self { return n }
        return nil
    }

    public var intValue: Int? {
        if case .number(let n) = self { return Int(n) }
        return nil
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var stringArrayValue: [String]? {
        if case .array(let arr) = self {
            return arr.compactMap { $0.stringValue }
        }
        return nil
    }
}

public struct HotkeySpec: Codable, Hashable, Sendable {
    public var keyCode: UInt32
    public var modifiers: [String] // "control", "option", "shift", "command"

    public init(keyCode: UInt32, modifiers: [String]) {
        self.keyCode = keyCode
        self.modifiers = Self.normalized(modifiers)
    }

    public static func normalized(_ mods: [String]) -> [String] {
        let order = ["control", "option", "shift", "command"]
        let set = Set(mods.map { $0.lowercased() })
        return order.filter { set.contains($0) }
    }

    public var carbonModifiers: UInt32 {
        var flags: UInt32 = 0
        for m in modifiers {
            switch m {
            case "command": flags |= UInt32(cmdKey)
            case "option": flags |= UInt32(optionKey)
            case "control": flags |= UInt32(controlKey)
            case "shift": flags |= UInt32(shiftKey)
            default: break
            }
        }
        return flags
    }

    public var cgEventFlags: CGEventFlags {
        var flags: CGEventFlags = []
        for m in modifiers {
            switch m {
            case "command": flags.insert(.maskCommand)
            case "option": flags.insert(.maskAlternate)
            case "control": flags.insert(.maskControl)
            case "shift": flags.insert(.maskShift)
            default: break
            }
        }
        return flags
    }

    public var displayString: String {
        let modSymbols = modifiers.map { mod -> String in
            switch mod {
            case "control": return "⌃"
            case "option": return "⌥"
            case "shift": return "⇧"
            case "command": return "⌘"
            default: return ""
            }
        }.joined()
        return modSymbols + KeyCodeTable.label(for: keyCode)
    }
}

public enum KeyCodeTable {
    public static func label(for keyCode: UInt32) -> String {
        switch keyCode {
        case UInt32(kVK_LeftArrow): return "←"
        case UInt32(kVK_RightArrow): return "→"
        case UInt32(kVK_UpArrow): return "↑"
        case UInt32(kVK_DownArrow): return "↓"
        case UInt32(kVK_Return): return "↩"
        case UInt32(kVK_Tab): return "Tab"
        case UInt32(kVK_Space): return "Space"
        case UInt32(kVK_Escape): return "Esc"
        case UInt32(kVK_Delete): return "⌫"
        case UInt32(kVK_ANSI_A): return "A"
        case UInt32(kVK_ANSI_B): return "B"
        case UInt32(kVK_ANSI_C): return "C"
        case UInt32(kVK_ANSI_D): return "D"
        case UInt32(kVK_ANSI_E): return "E"
        case UInt32(kVK_ANSI_F): return "F"
        case UInt32(kVK_ANSI_G): return "G"
        case UInt32(kVK_ANSI_H): return "H"
        case UInt32(kVK_ANSI_I): return "I"
        case UInt32(kVK_ANSI_J): return "J"
        case UInt32(kVK_ANSI_K): return "K"
        case UInt32(kVK_ANSI_L): return "L"
        case UInt32(kVK_ANSI_M): return "M"
        case UInt32(kVK_ANSI_N): return "N"
        case UInt32(kVK_ANSI_O): return "O"
        case UInt32(kVK_ANSI_P): return "P"
        case UInt32(kVK_ANSI_Q): return "Q"
        case UInt32(kVK_ANSI_R): return "R"
        case UInt32(kVK_ANSI_S): return "S"
        case UInt32(kVK_ANSI_T): return "T"
        case UInt32(kVK_ANSI_U): return "U"
        case UInt32(kVK_ANSI_V): return "V"
        case UInt32(kVK_ANSI_W): return "W"
        case UInt32(kVK_ANSI_X): return "X"
        case UInt32(kVK_ANSI_Y): return "Y"
        case UInt32(kVK_ANSI_Z): return "Z"
        case UInt32(kVK_ANSI_1): return "1"
        case UInt32(kVK_ANSI_2): return "2"
        case UInt32(kVK_ANSI_3): return "3"
        case UInt32(kVK_ANSI_4): return "4"
        case UInt32(kVK_ANSI_5): return "5"
        case UInt32(kVK_ANSI_6): return "6"
        case UInt32(kVK_ANSI_7): return "7"
        case UInt32(kVK_ANSI_8): return "8"
        case UInt32(kVK_ANSI_9): return "9"
        case UInt32(kVK_ANSI_0): return "0"
        default: return "#\(keyCode)"
        }
    }
}

public struct RigConfig: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var hasCompletedOnboarding: Bool
    public var launchAtLogin: Bool
    public var enabledModules: [String]
    public var hotkeys: [String: HotkeySpec]
    public var modules: [String: [String: JSONValue]]

    public init(
        schemaVersion: Int = RigConfig.currentSchemaVersion,
        hasCompletedOnboarding: Bool = false,
        launchAtLogin: Bool = false,
        enabledModules: [String] = [],
        hotkeys: [String: HotkeySpec] = RigConfig.defaultHotkeys,
        modules: [String: [String: JSONValue]] = RigConfig.defaultModuleSettings
    ) {
        self.schemaVersion = schemaVersion
        self.hasCompletedOnboarding = hasCompletedOnboarding
        self.launchAtLogin = launchAtLogin
        self.enabledModules = enabledModules
        self.hotkeys = hotkeys
        self.modules = modules
    }

    public static var defaultHotkeys: [String: HotkeySpec] {
        [
            "windowManager.leftHalf": HotkeySpec(keyCode: UInt32(kVK_LeftArrow), modifiers: ["control", "option"]),
            "windowManager.rightHalf": HotkeySpec(keyCode: UInt32(kVK_RightArrow), modifiers: ["control", "option"]),
            "windowManager.topHalf": HotkeySpec(keyCode: UInt32(kVK_UpArrow), modifiers: ["control", "option"]),
            "windowManager.bottomHalf": HotkeySpec(keyCode: UInt32(kVK_DownArrow), modifiers: ["control", "option"]),
            "windowManager.maximize": HotkeySpec(keyCode: UInt32(kVK_Return), modifiers: ["control", "option"]),
            "windowManager.center": HotkeySpec(keyCode: UInt32(kVK_ANSI_C), modifiers: ["control", "option"]),
            "windowManager.leftThird": HotkeySpec(keyCode: UInt32(kVK_ANSI_D), modifiers: ["control", "option"]),
            "windowManager.centerThird": HotkeySpec(keyCode: UInt32(kVK_ANSI_F), modifiers: ["control", "option"]),
            "windowManager.rightThird": HotkeySpec(keyCode: UInt32(kVK_ANSI_G), modifiers: ["control", "option"]),
            "windowManager.leftTwoThirds": HotkeySpec(keyCode: UInt32(kVK_ANSI_E), modifiers: ["control", "option"]),
            "windowManager.rightTwoThirds": HotkeySpec(keyCode: UInt32(kVK_ANSI_T), modifiers: ["control", "option"]),
            "windowManager.topLeftQuarter": HotkeySpec(keyCode: UInt32(kVK_ANSI_U), modifiers: ["control", "option"]),
            "windowManager.topRightQuarter": HotkeySpec(keyCode: UInt32(kVK_ANSI_I), modifiers: ["control", "option"]),
            "windowManager.bottomLeftQuarter": HotkeySpec(keyCode: UInt32(kVK_ANSI_J), modifiers: ["control", "option"]),
            "windowManager.bottomRightQuarter": HotkeySpec(keyCode: UInt32(kVK_ANSI_K), modifiers: ["control", "option"]),
            "windowManager.restore": HotkeySpec(keyCode: UInt32(kVK_Delete), modifiers: ["control", "option"]),
            "windowManager.nextDisplay": HotkeySpec(keyCode: UInt32(kVK_RightArrow), modifiers: ["control", "option", "command"]),
            "windowManager.previousDisplay": HotkeySpec(keyCode: UInt32(kVK_LeftArrow), modifiers: ["control", "option", "command"]),
            "windowSwitcher.cycle": HotkeySpec(keyCode: UInt32(kVK_Tab), modifiers: ["option"]),
            "keepAwake.toggle": HotkeySpec(keyCode: UInt32(kVK_ANSI_K), modifiers: ["control", "option", "command"])
        ]
    }

    public static var defaultModuleSettings: [String: [String: JSONValue]] {
        [
            RigModuleID.windowManager: [
                "gap": .number(8),
                "snapOnDrag": .bool(true)
            ],
            RigModuleID.windowSwitcher: [
                "liveThumbnails": .bool(false),
                "currentSpaceOnly": .bool(false)
            ],
            RigModuleID.menuBar: [
                "autoCollapseSeconds": .number(10)
            ],
            RigModuleID.systemMonitor: [
                "showInMenuBar": .bool(true),
                "showRunner": .bool(true),
                "customMetricsPath": .string("~/.config/rig/metrics.json")
            ],
            RigModuleID.display: [
                "brightnessStep": .number(6),
                "softwareFallback": .bool(true)
            ],
            RigModuleID.input: [
                "reverseMouseScroll": .bool(true),
                "scrollMultiplier": .number(1.0),
                "linearPointer": .bool(false),
                "sideButtonNavigation": .bool(true)
            ],
            RigModuleID.keepAwake: [
                "defaultDurationMinutes": .number(120),
                "preventDisplaySleep": .bool(true),
                "watchedBundleIDs": .array([])
            ],
            RigModuleID.quickToggles: [:]
        ]
    }
}
