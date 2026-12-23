import AppKit
import Carbon.HIToolbox
import Testing
@testable import CoreKit

@MainActor
struct HotkeyMenuTests {
    private func equivalent(_ key: Int, _ modifiers: [String] = ["control", "option"]) -> (key: String, modifiers: NSEvent.ModifierFlags)? {
        HotkeySpec(keyCode: UInt32(key), modifiers: modifiers).menuKeyEquivalent
    }

    private func character(_ code: Int) -> String {
        String(Character(UnicodeScalar(code)!))
    }

    @Test func modifiersCarryOver() {
        #expect(equivalent(kVK_LeftArrow, ["control", "option"])?.modifiers == [.control, .option])
        #expect(equivalent(kVK_LeftArrow, ["command", "shift"])?.modifiers == [.command, .shift])
    }

    @Test func keysWithoutACharacterUseTheirMenuCharacter() {
        #expect(equivalent(kVK_LeftArrow)?.key == character(NSLeftArrowFunctionKey))
        #expect(equivalent(kVK_Return)?.key == "\r")
        #expect(equivalent(kVK_Space)?.key == " ")
        #expect(equivalent(kVK_F1)?.key == character(NSF1FunctionKey))
        #expect(equivalent(kVK_F12)?.key == character(NSF12FunctionKey))
    }

    /// An uppercase key equivalent would add Shift to the shortcut the menu shows.
    @Test func lettersAreLowercase() {
        let key = equivalent(kVK_ANSI_K)?.key
        #expect(key != nil)
        #expect(key == key?.lowercased())
    }

    @Test func voiceOverUsesControlAndOptionTogether() {
        #expect(HotkeySpec(keyCode: 0, modifiers: ["control", "option", "command"]).usesVoiceOverModifiers)
        #expect(!HotkeySpec(keyCode: 0, modifiers: ["option"]).usesVoiceOverModifiers)
    }

    @Test func anActionRunsOnlyWhileItsModuleIsBound() {
        let store = ConfigStore(configFileURL: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json"))
        let registry = HotkeyRegistry(configStore: store, carbonEngine: CarbonHotkeyEngine())
        var runs = 0
        registry.registerDescriptor(HotkeyDescriptor(id: "m.act", moduleID: "m", moduleName: "M", actionTitle: "Act"))
        #expect(!registry.canPerform("m.act"))
        // No shortcut is set, so nothing registers with the system.
        registry.bindCarbonAction(id: "m.act") { runs += 1 }
        #expect(registry.canPerform("m.act"))
        registry.perform("m.act")
        #expect(runs == 1)
        registry.unbindAllForModule("m")
        #expect(!registry.canPerform("m.act"))
        registry.perform("m.act")
        #expect(runs == 1)
    }

    @Test func verbatimTextIsKeptAsIs() {
        for text in ["Close", "100% %@ %d", "이름 \\(x).png", ""] {
            #expect(String(localized: .verbatim(text)) == text)
            // As a key it would be looked up, and a file named "Close" would be translated.
            #expect(LocalizedStringResource.verbatim(text).key == "%@")
        }
    }
}
