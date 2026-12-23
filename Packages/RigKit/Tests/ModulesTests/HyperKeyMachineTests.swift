import CoreKit
import Foundation
import Testing
@testable import InputControl

struct HyperKeyMachineTests {
    private func machine() -> HyperKeyMachine {
        var machine = HyperKeyMachine()
        machine.enabled = true
        machine.tapEscape = true
        return machine
    }

    private func neverProbed() -> Bool {
        Issue.record("the HID state should not be read here")
        return true
    }

    @Test func tappingCapsLockAloneSendsEscape() {
        var hyper = machine()
        #expect(hyper.handle(isTrigger: true, kind: .keyDown, now: 10, triggerIsDown: neverProbed) == .swallow)
        #expect(hyper.handle(isTrigger: true, kind: .keyUp, now: 10.1, triggerIsDown: neverProbed) == .swallowAndSendEscape)
        #expect(!hyper.held)
    }

    @Test func holdingCapsLockAddsHyperToOtherKeys() {
        var hyper = machine()
        _ = hyper.handle(isTrigger: true, kind: .keyDown, now: 10, triggerIsDown: neverProbed)
        #expect(hyper.handle(isTrigger: false, kind: .keyDown, now: 10.05, triggerIsDown: neverProbed) == .addHyperFlags)
        #expect(hyper.handle(isTrigger: false, kind: .keyUp, now: 10.08, triggerIsDown: neverProbed) == .addHyperFlags)
        #expect(hyper.handle(isTrigger: false, kind: .other, now: 10.09, triggerIsDown: neverProbed) == .passThrough)
        // Used with another key, so releasing it is not a tap.
        #expect(hyper.handle(isTrigger: true, kind: .keyUp, now: 10.1, triggerIsDown: neverProbed) == .swallow)
        #expect(hyper.handle(isTrigger: false, kind: .keyDown, now: 10.2, triggerIsDown: neverProbed) == .passThrough)
    }

    @Test func aLongPressIsNotATap() {
        var hyper = machine()
        _ = hyper.handle(isTrigger: true, kind: .keyDown, now: 10, triggerIsDown: neverProbed)
        #expect(hyper.handle(isTrigger: true, kind: .keyUp, now: 10.5, triggerIsDown: neverProbed) == .swallow)
        hyper.tapEscape = false
        _ = hyper.handle(isTrigger: true, kind: .keyDown, now: 11, triggerIsDown: neverProbed)
        #expect(hyper.handle(isTrigger: true, kind: .keyUp, now: 11.1, triggerIsDown: neverProbed) == .swallow)
    }

    @Test func disabledPassesEverything() {
        var hyper = HyperKeyMachine()
        #expect(hyper.handle(isTrigger: true, kind: .keyDown, now: 10, triggerIsDown: neverProbed) == .passThrough)
        #expect(hyper.handle(isTrigger: false, kind: .keyDown, now: 10.1, triggerIsDown: neverProbed) == .passThrough)
        #expect(hyper.handle(isTrigger: true, kind: .keyUp, now: 10.2, triggerIsDown: neverProbed) == .passThrough)
    }

    @Test func aLostKeyUpDoesNotLeaveHyperStuck() {
        var hyper = machine()
        _ = hyper.handle(isTrigger: true, kind: .keyDown, now: 10, triggerIsDown: neverProbed)
        // F18's key-up never arrives. Later, the HID state says it is up (C6).
        var probes = 0
        let action = hyper.handle(isTrigger: false, kind: .keyDown, now: 30, triggerIsDown: {
            probes += 1
            return false
        })
        #expect(action == .passThrough)
        #expect(probes == 1)
        #expect(!hyper.held)
        #expect(hyper.handle(isTrigger: false, kind: .keyDown, now: 30.1, triggerIsDown: neverProbed) == .passThrough)
    }

    @Test func aLongHoldIsConfirmedOnceAndKept() {
        var hyper = machine()
        _ = hyper.handle(isTrigger: true, kind: .keyDown, now: 10, triggerIsDown: neverProbed)
        var probes = 0
        let probe: () -> Bool = {
            probes += 1
            return true
        }
        #expect(hyper.handle(isTrigger: false, kind: .keyDown, now: 13, triggerIsDown: probe) == .addHyperFlags)
        #expect(hyper.handle(isTrigger: false, kind: .keyDown, now: 13.5, triggerIsDown: probe) == .addHyperFlags)
        #expect(probes == 1)
    }

    @Test func autorepeatOfTheTriggerKeepsTheHoldConfirmed() {
        var hyper = machine()
        _ = hyper.handle(isTrigger: true, kind: .keyDown, now: 10, triggerIsDown: neverProbed)
        _ = hyper.handle(isTrigger: true, kind: .keyDown, now: 14, triggerIsDown: neverProbed)
        #expect(hyper.handle(isTrigger: false, kind: .keyDown, now: 15, triggerIsDown: neverProbed) == .addHyperFlags)
        // The press started at 10, so the release is still not a tap.
        #expect(hyper.handle(isTrigger: true, kind: .keyUp, now: 15.1, triggerIsDown: neverProbed) == .swallow)
    }

    @Test func laneResetClearsTheHold() {
        var hyper = machine()
        _ = hyper.handle(isTrigger: true, kind: .keyDown, now: 10, triggerIsDown: neverProbed)
        hyper.reset()
        #expect(!hyper.held)
        #expect(hyper.handle(isTrigger: false, kind: .keyDown, now: 10.1, triggerIsDown: neverProbed) == .passThrough)
    }
}

struct InputControlConfigTests {
    private func decode(_ stored: [String: JSONValue]) -> InputControlConfig {
        LenientConfigDecoder.decode(InputControlConfig.self, from: stored, default: InputControlConfig()).sanitized()
    }

    @Test func scrollMultiplierIsClamped() {
        #expect(decode(["scrollMultiplier": .number(12)]).scrollMultiplier == 3.0)
        #expect(decode(["scrollMultiplier": .number(0.1)]).scrollMultiplier == 0.5)
        var config = InputControlConfig()
        config.scrollMultiplier = .nan
        #expect(config.sanitized().scrollMultiplier == 1.0)
    }

    @Test func legacyInputSourceKeysStillDecide() {
        #expect(decode(["inputSourceAutoSwitch": .bool(false)]).inputSourceMode == .off)
        #expect(decode(["rememberPerAppInputSource": .bool(false)]).inputSourceMode == .rules)
        #expect(decode(["appInputSourceRules": .object(["com.apple.Terminal": .string("com.apple.keylayout.ABC")])]).inputSourceMode == .rules)
        #expect(decode([:]).inputSourceMode == .remember)
        #expect(decode(["inputSourceMode": .string("off"), "inputSourceAutoSwitch": .bool(true)]).inputSourceMode == .off)
    }

    @Test func aMalformedFieldFallsBackToItsDefaultOnly() {
        let config = decode(["hyperkeyEnabled": .string("yes"), "reverseMouseScroll": .bool(false)])
        #expect(config.hyperkeyEnabled == false)
        #expect(config.reverseMouseScroll == false)
    }
}

struct LinearPointerRetirementTests {
    private func decode(_ stored: [String: JSONValue]) -> InputControlConfig {
        LenientConfigDecoder.decode(InputControlConfig.self, from: stored, default: InputControlConfig())
    }

    /// Only someone who used the old setting is told that it moved to macOS.
    @Test func onlyAnOldTrueIsKept() {
        #expect(decode(["linearPointer": .bool(true)]).linearPointer == true)
        #expect(decode(["linearPointer": .bool(false)]).linearPointer == nil)
        #expect(decode([:]).linearPointer == nil)
    }

    @Test func onceToldTheKeyIsGone() throws {
        var config = decode(["linearPointer": .bool(true), "smoothScroll": .bool(true)])
        config.linearPointer = nil
        let saved = try JSONDecoder().decode([String: JSONValue].self, from: JSONEncoder().encode(config))
        #expect(saved["linearPointer"] == nil)
        #expect(saved["smoothScroll"] == .bool(true))
    }
}
