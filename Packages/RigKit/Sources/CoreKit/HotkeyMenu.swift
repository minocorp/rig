import AppKit
import Carbon

public extension HotkeySpec {
    /// VoiceOver takes every key pressed together with Control and Option.
    var usesVoiceOverModifiers: Bool {
        modifiers.contains("control") && modifiers.contains("option")
    }

    /// The shortcut as an `NSMenuItem` shows it, or nil for keys a menu cannot display.
    var menuKeyEquivalent: (key: String, modifiers: NSEvent.ModifierFlags)? {
        guard let key = KeyCodeTable.menuKey(for: keyCode) else { return nil }
        var flags: NSEvent.ModifierFlags = []
        for modifier in modifiers {
            switch modifier {
            case "command": flags.insert(.command)
            case "option": flags.insert(.option)
            case "control": flags.insert(.control)
            case "shift": flags.insert(.shift)
            default: break
            }
        }
        return (key, flags)
    }
}

extension KeyCodeTable {
    static func menuKey(for keyCode: UInt32) -> String? {
        func function(_ code: Int) -> String? { UnicodeScalar(code).map { String(Character($0)) } }
        switch Int(keyCode) {
        case kVK_LeftArrow: return function(NSLeftArrowFunctionKey)
        case kVK_RightArrow: return function(NSRightArrowFunctionKey)
        case kVK_UpArrow: return function(NSUpArrowFunctionKey)
        case kVK_DownArrow: return function(NSDownArrowFunctionKey)
        case kVK_Return: return "\r"
        case kVK_Tab: return "\t"
        case kVK_Space: return " "
        case kVK_Escape: return "\u{1B}"
        case kVK_Delete: return "\u{8}"
        case kVK_ForwardDelete: return "\u{7F}"
        case kVK_Home: return function(NSHomeFunctionKey)
        case kVK_End: return function(NSEndFunctionKey)
        case kVK_PageUp: return function(NSPageUpFunctionKey)
        case kVK_PageDown: return function(NSPageDownFunctionKey)
        default:
            let label = label(for: keyCode)
            if isFunctionKey(keyCode), let number = Int(label.dropFirst()) {
                return function(NSF1FunctionKey + number - 1)
            }
            return label.count == 1 ? label.lowercased() : nil
        }
    }
}
