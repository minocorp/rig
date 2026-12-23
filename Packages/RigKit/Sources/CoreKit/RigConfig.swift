import Foundation
import Carbon
import PlatformCBridge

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

    /// The number as an Int, or nil when it is not a whole number in Int's range (K11).
    public var intValue: Int? {
        if case .number(let n) = self { return Int(exactly: n) }
        return nil
    }

    /// False if this value contains NaN or infinity, which JSON cannot encode: storing one
    /// would make every later save fail (K11).
    public var isEncodable: Bool {
        switch self {
        case .number(let n): return n.isFinite
        case .array(let values): return values.allSatisfy(\.isEncodable)
        case .object(let values): return values.values.allSatisfy(\.isEncodable)
        case .string, .bool, .null: return true
        }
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
    public var modifiers: [String]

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

    public func matches(keyCode: UInt32, cgFlags: CGEventFlags) -> Bool {
        guard self.keyCode == keyCode else { return false }
        let mask: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        return cgFlags.intersection(mask) == cgEventFlags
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

public enum HotkeyBinding: Codable, Equatable, Sendable {
    case assigned(HotkeySpec)
    case cleared

    public var spec: HotkeySpec? {
        if case .assigned(let s) = self { return s }
        return nil
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .cleared
        } else if let spec = try? container.decode(HotkeySpec.self) {
            self = .assigned(spec)
        } else {
            self = .cleared
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .assigned(let spec):
            try container.encode(spec)
        case .cleared:
            try container.encodeNil()
        }
    }
}

public enum KeyCodeTable {
    public static func isFunctionKey(_ keyCode: UInt32) -> Bool {
        switch keyCode {
        case UInt32(kVK_F1), UInt32(kVK_F2), UInt32(kVK_F3), UInt32(kVK_F4),
             UInt32(kVK_F5), UInt32(kVK_F6), UInt32(kVK_F7), UInt32(kVK_F8),
             UInt32(kVK_F9), UInt32(kVK_F10), UInt32(kVK_F11), UInt32(kVK_F12),
             UInt32(kVK_F13), UInt32(kVK_F14), UInt32(kVK_F15), UInt32(kVK_F16),
             UInt32(kVK_F17), UInt32(kVK_F18), UInt32(kVK_F19), UInt32(kVK_F20):
            return true
        default:
            return false
        }
    }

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
        case UInt32(kVK_ForwardDelete): return "⌦"
        case UInt32(kVK_Home): return "↖"
        case UInt32(kVK_End): return "↘"
        case UInt32(kVK_PageUp): return "⇞"
        case UInt32(kVK_PageDown): return "⇟"
        case UInt32(kVK_F1): return "F1"
        case UInt32(kVK_F2): return "F2"
        case UInt32(kVK_F3): return "F3"
        case UInt32(kVK_F4): return "F4"
        case UInt32(kVK_F5): return "F5"
        case UInt32(kVK_F6): return "F6"
        case UInt32(kVK_F7): return "F7"
        case UInt32(kVK_F8): return "F8"
        case UInt32(kVK_F9): return "F9"
        case UInt32(kVK_F10): return "F10"
        case UInt32(kVK_F11): return "F11"
        case UInt32(kVK_F12): return "F12"
        case UInt32(kVK_F13): return "F13"
        case UInt32(kVK_F14): return "F14"
        case UInt32(kVK_F15): return "F15"
        case UInt32(kVK_F16): return "F16"
        case UInt32(kVK_F17): return "F17"
        case UInt32(kVK_F18): return "F18"
        case UInt32(kVK_F19): return "F19"
        case UInt32(kVK_F20): return "F20"
        case UInt32(kVK_ANSI_Minus): return "-"
        case UInt32(kVK_ANSI_Equal): return "="
        case UInt32(kVK_ANSI_LeftBracket): return "["
        case UInt32(kVK_ANSI_RightBracket): return "]"
        case UInt32(kVK_ANSI_Backslash): return "\\"
        case UInt32(kVK_ANSI_Semicolon): return ";"
        case UInt32(kVK_ANSI_Quote): return "'"
        case UInt32(kVK_ANSI_Comma): return ","
        case UInt32(kVK_ANSI_Period): return "."
        case UInt32(kVK_ANSI_Slash): return "/"
        case UInt32(kVK_ANSI_Grave): return "`"
        default:
            return KeyboardLayoutCache.shared.character(for: keyCode) ?? "#\(keyCode)"
        }
    }
}

public struct RigConfig: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 4

    public var schemaVersion: Int
    public var hasCompletedOnboarding: Bool
    public var launchAtLogin: Bool
    public var enabledModules: [String]
    public var pinnedControlCenterModules: [String]
    public var hotkeys: [String: HotkeyBinding]
    public var modules: [String: [String: JSONValue]]

    public init(
        schemaVersion: Int = RigConfig.currentSchemaVersion,
        hasCompletedOnboarding: Bool = false,
        launchAtLogin: Bool = false,
        enabledModules: [String] = [],
        pinnedControlCenterModules: [String] = RigConfig.defaultPinnedControlCenterModules,
        hotkeys: [String: HotkeyBinding] = [:],
        modules: [String: [String: JSONValue]] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.hasCompletedOnboarding = hasCompletedOnboarding
        self.launchAtLogin = launchAtLogin
        self.enabledModules = enabledModules
        self.pinnedControlCenterModules = pinnedControlCenterModules
        self.hotkeys = hotkeys
        self.modules = modules
    }

    public static var defaultPinnedControlCenterModules: [String] {
        [
            RigModuleID.audioControl,
            RigModuleID.display,
            RigModuleID.keepAwake,
            RigModuleID.systemMonitor,
            RigModuleID.menuBar,
            RigModuleID.macosTweaks
        ]
    }

    /// Decodes field by field: a missing or malformed field becomes its default instead of
    /// failing the whole file (§7). Only JSON that is not an object at all fails.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = (try? c.decodeIfPresent(Int.self, forKey: .schemaVersion)) ?? 1
        self.hasCompletedOnboarding = (try? c.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding)) ?? false
        self.launchAtLogin = (try? c.decodeIfPresent(Bool.self, forKey: .launchAtLogin)) ?? false
        self.enabledModules = (try? c.decodeIfPresent([String].self, forKey: .enabledModules)) ?? []
        self.pinnedControlCenterModules = (try? c.decodeIfPresent([String].self, forKey: .pinnedControlCenterModules))
            ?? Self.defaultPinnedControlCenterModules
        self.hotkeys = (try? c.decodeIfPresent([String: HotkeyBinding].self, forKey: .hotkeys)) ?? [:]
        self.modules = (try? c.decodeIfPresent([String: [String: JSONValue]].self, forKey: .modules)) ?? [:]
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case hasCompletedOnboarding
        case launchAtLogin
        case enabledModules
        case pinnedControlCenterModules
        case hotkeys
        case modules
    }
}
