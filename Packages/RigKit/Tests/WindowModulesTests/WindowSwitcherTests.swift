import Carbon.HIToolbox
import CoreGraphics
import CoreKit
import Testing
@testable import WindowSwitcher

struct SwitcherKeyMachineTests {
    private let option: CGEventFlags = [.maskAlternate]
    private let optionShift: CGEventFlags = [.maskAlternate, .maskShift]

    private func chars(_ code: UInt32) -> String? {
        switch Int(code) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_W: return "w"
        case kVK_ANSI_Q: return "q"
        case kVK_ANSI_M: return "m"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_Semicolon: return ";"
        default: return nil
        }
    }

    private func down(_ machine: inout SwitcherKeyMachine, _ key: Int, _ flags: CGEventFlags) -> SwitcherKeyMachine.Output {
        machine.handle(type: .keyDown, keyCode: UInt32(key), flags: flags, searchCharacter: chars)
    }

    private func flags(_ machine: inout SwitcherKeyMachine, _ flags: CGEventFlags) -> SwitcherKeyMachine.Output {
        machine.handle(type: .flagsChanged, keyCode: 0, flags: flags, searchCharacter: chars)
    }

    @Test func optionTabBeginsASessionAndSwallows() {
        var m = SwitcherKeyMachine()
        let out = down(&m, kVK_Tab, option)
        #expect(out == .init(decision: .swallow, command: .begin(sessionID: 1, reverse: false)))
        #expect(m.isActive)
        #expect(m.pendingSteps == 1)
    }

    @Test func optionShiftTabBeginsInReverse() {
        var m = SwitcherKeyMachine()
        #expect(down(&m, kVK_Tab, optionShift).command == .begin(sessionID: 1, reverse: true))
        #expect(m.pendingSteps == -1)
    }

    @Test func otherKeysPassThroughWhileInactive() {
        var m = SwitcherKeyMachine()
        #expect(down(&m, kVK_ANSI_A, []) == .passThrough)
        #expect(down(&m, kVK_Tab, []) == .passThrough)
        #expect(m.handle(type: .keyUp, keyCode: UInt32(kVK_Tab), flags: [], searchCharacter: chars) == .passThrough)
        #expect(flags(&m, []) == .passThrough)
    }

    @Test func stepsCountUntilLoaded() {
        var m = SwitcherKeyMachine()
        _ = down(&m, kVK_Tab, option)
        #expect(down(&m, kVK_Tab, option).command == .step(reverse: false))
        #expect(down(&m, kVK_Tab, optionShift).command == .step(reverse: true))
        #expect(down(&m, kVK_Tab, option).command == .step(reverse: false))
        #expect(m.pendingSteps == 2)
        _ = m.collectionDidLoad(session: 1)
        _ = down(&m, kVK_Tab, option)
        #expect(m.pendingSteps == 2)
    }

    @Test func releasingOptionCommits() {
        var m = SwitcherKeyMachine()
        _ = down(&m, kVK_Tab, option)
        _ = m.collectionDidLoad(session: 1)
        #expect(m.handle(type: .keyUp, keyCode: UInt32(kVK_Tab), flags: option, searchCharacter: chars) == .swallow)
        #expect(flags(&m, []) == .init(decision: .swallow, command: .commit(sessionID: 1)))
        #expect(!m.isActive)
        #expect(!m.pendingCommitOnLoad)
        #expect(m.isLoaded(session: 1))
    }

    @Test func releaseBeforeLoadCommitsOnLoad() {
        var m = SwitcherKeyMachine()
        _ = down(&m, kVK_Tab, option)
        _ = flags(&m, [])
        #expect(m.pendingCommitOnLoad)
        let loaded = m.collectionDidLoad(session: 1)
        #expect(loaded?.isActive == false)
        let first = m.consumePendingCommit(session: 1)
        let second = m.consumePendingCommit(session: 1)
        #expect(first)
        #expect(!second)
    }

    @Test func shiftAloneDoesNotEndTheSession() {
        var m = SwitcherKeyMachine()
        _ = down(&m, kVK_Tab, option)
        #expect(flags(&m, optionShift) == .passThrough)
        #expect(m.isActive)
    }

    /// W3: the release was lost. The next key must not be swallowed and nothing is focused.
    @Test func keyDownWithoutHoldModifierEndsAStaleSession() {
        var m = SwitcherKeyMachine()
        _ = down(&m, kVK_Tab, option)
        _ = m.collectionDidLoad(session: 1)
        let out = down(&m, kVK_ANSI_A, [])
        #expect(out == .init(decision: .passThrough, command: .cancel(sessionID: 1)))
        #expect(!m.isActive)
        #expect(!m.pendingCommitOnLoad)
        #expect(m.handle(type: .keyUp, keyCode: UInt32(kVK_ANSI_A), flags: [], searchCharacter: chars) == .passThrough)
        #expect(down(&m, kVK_ANSI_A, []) == .passThrough)
    }

    @Test func staleSessionBeforeLoadDoesNotCommitLater() {
        var m = SwitcherKeyMachine()
        _ = down(&m, kVK_Tab, option)
        _ = down(&m, kVK_Return, [])
        // Return without Option is itself proof the release was lost.
        #expect(!m.isActive)
        #expect(!m.pendingCommitOnLoad)
    }

    @Test func removedShortcutEndsTheSession() {
        var m = SwitcherKeyMachine()
        _ = down(&m, kVK_Tab, option)
        m.cycleSpec = nil
        #expect(down(&m, kVK_ANSI_A, option).command == .cancel(sessionID: 1))
        #expect(!m.isActive)
    }

    @Test func laneResetEndsTheSessionAndInvalidatesTheLoad() {
        var m = SwitcherKeyMachine()
        _ = down(&m, kVK_Tab, option)
        #expect(m.laneDidReset() == 1)
        #expect(!m.isActive)
        #expect(m.collectionDidLoad(session: 1) == nil)
        #expect(m.laneDidReset() == nil)
        #expect(down(&m, kVK_ANSI_A, option) == .passThrough)
    }

    @Test func escapeClearsSearchThenCancels() {
        var m = SwitcherKeyMachine()
        _ = down(&m, kVK_Tab, option)
        #expect(down(&m, kVK_ANSI_A, option).command == .appendSearch("a"))
        #expect(m.hasSearchQuery)
        #expect(down(&m, kVK_Escape, option).command == .clearSearch)
        #expect(m.isActive)
        #expect(down(&m, kVK_Escape, option) == .init(decision: .swallow, command: .cancel(sessionID: 1)))
        #expect(!m.isActive)
    }

    @Test func returnCommits() {
        var m = SwitcherKeyMachine()
        _ = down(&m, kVK_Tab, option)
        #expect(down(&m, kVK_Return, option) == .init(decision: .swallow, command: .commit(sessionID: 1)))
        #expect(m.pendingCommitOnLoad)
    }

    @Test(arguments: [(kVK_ANSI_W, "w", SwitcherCommand.closeSelected), (kVK_ANSI_Q, "q", .quitSelected), (kVK_ANSI_M, "m", .toggleMinimizeSelected)])
    func windowActionsNeedCommand(key: Int, letter: String, action: SwitcherCommand) {
        var m = SwitcherKeyMachine()
        _ = down(&m, kVK_Tab, option)
        // The first letter typed is search text too.
        #expect(down(&m, key, option).command == .appendSearch(letter))
        #expect(down(&m, key, [.maskAlternate, .maskCommand]).command == action)
        #expect(down(&m, key, option).command == .appendSearch(letter))
    }

    @Test func shortcutHeldWithCommandUsesOptionForActions() {
        var m = SwitcherKeyMachine()
        m.cycleSpec = HotkeySpec(keyCode: UInt32(kVK_Tab), modifiers: ["command"])
        _ = down(&m, kVK_Tab, .maskCommand)
        #expect(down(&m, kVK_ANSI_Q, .maskCommand).command == .appendSearch("q"))
        #expect(down(&m, kVK_ANSI_Q, [.maskCommand, .maskAlternate]).command == .quitSelected)
        #expect(SwitcherKeyMachine.actionModifierSymbol(for: m.cycleSpec) == "⌥")
        #expect(SwitcherKeyMachine.actionModifierSymbol(for: SwitcherKeyMachine.defaultCycleSpec) == "⌘")
    }

    @Test func shortcutHeldWithEveryOtherModifierUsesShiftForActions() {
        var m = SwitcherKeyMachine()
        m.cycleSpec = HotkeySpec(keyCode: UInt32(kVK_ANSI_Grave), modifiers: ["control", "option", "command"])
        let held: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
        _ = down(&m, kVK_ANSI_Grave, held)
        #expect(down(&m, kVK_ANSI_W, held).command == .appendSearch("w"))
        #expect(down(&m, kVK_ANSI_W, held.union(.maskShift)).command == .closeSelected)
        #expect(SwitcherKeyMachine.actionModifierSymbol(for: m.cycleSpec) == "⇧")
        let all = HotkeySpec(keyCode: UInt32(kVK_ANSI_Grave), modifiers: ["control", "option", "shift", "command"])
        #expect(SwitcherKeyMachine.actionModifierSymbol(for: all) == nil)
    }

    @Test func unknownKeysAreSwallowedWithoutCommand() {
        var m = SwitcherKeyMachine()
        _ = down(&m, kVK_Tab, option)
        #expect(down(&m, kVK_ANSI_Semicolon, option) == .swallow)
        #expect(down(&m, kVK_F5, option) == .swallow)
    }

    @Test func dismissOfAnOlderSessionLeavesTheNewOneAlone() {
        var m = SwitcherKeyMachine()
        _ = down(&m, kVK_Tab, option)
        _ = down(&m, kVK_Escape, option)
        _ = down(&m, kVK_Tab, option)
        #expect(m.sessionID == 2)
        m.didDismiss(session: 1)
        #expect(m.isActive)
        m.didDismiss(session: 2)
        #expect(!m.isActive)
    }

    @Test func customShortcutWithCommand() {
        var m = SwitcherKeyMachine()
        m.cycleSpec = HotkeySpec(keyCode: UInt32(kVK_ANSI_Grave), modifiers: ["command"])
        #expect(down(&m, kVK_ANSI_Grave, [.maskCommand]).command == .begin(sessionID: 1, reverse: false))
        #expect(flags(&m, [.maskAlternate]).command == .commit(sessionID: 1))
    }

    @Test func searchTextFiltersCharacters() {
        #expect(SwitcherKeyMachine.searchText(keyCode: UInt32(kVK_Space)) { _ in nil } == " ")
        #expect(SwitcherKeyMachine.searchText(keyCode: 0) { _ in "Ä" } == "ä")
        #expect(SwitcherKeyMachine.searchText(keyCode: 0) { _ in "." } == ".")
        #expect(SwitcherKeyMachine.searchText(keyCode: 0) { _ in ";" } == nil)
        #expect(SwitcherKeyMachine.searchText(keyCode: 0) { _ in "" } == nil)
    }
}

struct SwitcherOrderingTests {
    private func key(
        minimized: Bool = false,
        onScreen: Bool = false,
        z: Int = .max,
        window: Double = 0,
        app: Double = 0,
        name: String = "App"
    ) -> SwitcherOrderKey {
        SwitcherOrderKey(
            isMinimized: minimized,
            isOnScreen: onScreen,
            zOrderRank: z,
            windowLastFocused: window,
            appLastActivated: app,
            appName: name
        )
    }

    @Test func ordersVisibleBeforeMinimizedAndOnScreenByZOrder() {
        let keys = [
            key(minimized: true, window: 100),
            key(onScreen: false, window: 50),
            key(onScreen: true, z: 2),
            key(onScreen: true, z: 0)
        ]
        let sorted = keys.sorted(by: SwitcherWindowCollector.isOrderedBefore)
        #expect(sorted == [keys[3], keys[2], keys[1], keys[0]])
    }

    @Test func offScreenWindowsByRecencyThenAppThenName() {
        let keys = [
            key(window: 0, app: 0, name: "Zed"),
            key(window: 0, app: 0, name: "alpha"),
            key(window: 0, app: 5),
            key(window: 9)
        ]
        let sorted = keys.sorted(by: SwitcherWindowCollector.isOrderedBefore)
        #expect(sorted == [keys[3], keys[2], keys[1], keys[0]])
    }

    @Test func visitsRecentlyUsedAppsFirst() {
        let apps = [
            SwitcherApp(pid: 10, name: "A", lastActivated: 0),
            SwitcherApp(pid: 11, name: "B", lastActivated: 20),
            SwitcherApp(pid: 12, name: "C", lastActivated: 0),
            SwitcherApp(pid: 13, name: "D", lastActivated: 30)
        ]
        #expect(SwitcherWindowCollector.visitOrder(apps).map(\.pid) == [13, 11, 10, 12])
    }

    @Test func selectionIndexWrapsBothWays() {
        #expect(SwitcherWindowCollector.selectionIndex(steps: 1, count: 3) == 1)
        #expect(SwitcherWindowCollector.selectionIndex(steps: 4, count: 3) == 1)
        #expect(SwitcherWindowCollector.selectionIndex(steps: -1, count: 3) == 2)
        #expect(SwitcherWindowCollector.selectionIndex(steps: -7, count: 3) == 2)
        #expect(SwitcherWindowCollector.selectionIndex(steps: 5, count: 1) == 0)
        #expect(SwitcherWindowCollector.selectionIndex(steps: 5, count: 0) == 0)
    }

    @Test func keepsStandardWindowsAndDialogsAndUnreadableRoles() {
        #expect(SwitcherWindowCollector.isSwitchable(role: "AXWindow", subrole: "AXStandardWindow"))
        #expect(SwitcherWindowCollector.isSwitchable(role: "AXWindow", subrole: "AXDialog"))
        #expect(SwitcherWindowCollector.isSwitchable(role: nil, subrole: nil))
        #expect(!SwitcherWindowCollector.isSwitchable(role: "AXSheet", subrole: nil))
        #expect(!SwitcherWindowCollector.isSwitchable(role: "AXWindow", subrole: "AXFloatingWindow"))
    }

    @Test func titleFallsBackToTheAppName() {
        #expect(SwitcherWindowCollector.displayTitle("  Inbox  ", appName: "Mail") == "Inbox")
        #expect(SwitcherWindowCollector.displayTitle("   ", appName: "Mail") == "Mail")
        #expect(SwitcherWindowCollector.displayTitle(nil, appName: "Mail") == "Mail")
    }

    @Test func tinyWindowsAreSkipped() {
        #expect(SwitcherWindowCollector.isTooSmall(CGSize(width: 59, height: 300)))
        #expect(SwitcherWindowCollector.isTooSmall(CGSize(width: 300, height: 39)))
        #expect(!SwitcherWindowCollector.isTooSmall(CGSize(width: 60, height: 40)))
    }
}

struct SwitcherHistoryTests {
    @Test func prunesClosedWindowsAndQuitApps() {
        var history = SwitcherHistory()
        history.appActivated(10, at: 1)
        history.appActivated(11, at: 2)
        history.windowFocused(100, at: 1)
        history.windowFocused(101, at: 2)
        history.prune(liveWindowIDs: [101], livePIDs: [11])
        #expect(history.appLastActivated == [11: 2])
        #expect(history.windowLastFocused == [101: 2])
    }

    @Test func unreadableWindowListPrunesNoWindows() {
        var history = SwitcherHistory()
        history.windowFocused(100, at: 1)
        history.prune(liveWindowIDs: nil, livePIDs: [])
        #expect(history.windowLastFocused == [100: 1])
    }

    @Test func ignoresInvalidIdentifiers() {
        var history = SwitcherHistory()
        history.appActivated(-1, at: 1)
        history.appActivated(0, at: 1)
        history.windowFocused(nil, at: 1)
        history.windowFocused(kCGNullWindowID, at: 1)
        #expect(history.appLastActivated.isEmpty)
        #expect(history.windowLastFocused.isEmpty)
    }

    @Test func windowMapIsBounded() {
        var history = SwitcherHistory()
        for id in 1...(SwitcherHistory.maxWindows + 20) {
            history.windowFocused(CGWindowID(id), at: Double(id))
        }
        #expect(history.windowLastFocused.count == SwitcherHistory.maxWindows)
        #expect(history.windowLastFocused[1] == nil)
        #expect(history.windowLastFocused[CGWindowID(SwitcherHistory.maxWindows + 20)] != nil)
    }
}

struct WindowSwitcherConfigTests {
    @Test func decodesMissingKeysAsDefaults() {
        let config = LenientConfigDecoder.decode(
            WindowSwitcherConfig.self,
            from: ["liveThumbnails": .bool(true), "showMinimized": .string("yes")],
            default: WindowSwitcherConfig()
        ).sanitized()
        #expect(config.liveThumbnails)
        #expect(config.showMinimized)
        #expect(!config.currentSpaceOnly)
    }
}
