import CoreGraphics
import CoreKit
import Foundation
import Testing
@testable import WindowManager

private let screen = ScreenRect(
    visible: CGRect(x: 0, y: 25, width: 1000, height: 775),
    full: CGRect(x: 0, y: 0, width: 1000, height: 800)
)
private let rightScreen = ScreenRect(
    visible: CGRect(x: 1000, y: 0, width: 800, height: 600),
    full: CGRect(x: 1000, y: 0, width: 800, height: 600)
)

struct WindowGeometryTests {
    @Test func halvesSplitTheUsableAreaWithOneGap() {
        let left = WindowGeometry.targetFrame(action: .leftHalf, in: screen.visible, gap: 8, currentSize: .zero)
        let right = WindowGeometry.targetFrame(action: .rightHalf, in: screen.visible, gap: 8, currentSize: .zero)
        #expect(left == CGRect(x: 8, y: 33, width: 488, height: 759))
        #expect(right.minX == left.maxX + 8)
        #expect(right.maxX == screen.visible.maxX - 8)
    }

    @Test func thirdsCoverTheUsableWidth() {
        let l = WindowGeometry.targetFrame(action: .leftThird, in: screen.visible, gap: 0, currentSize: .zero)
        let c = WindowGeometry.targetFrame(action: .centerThird, in: screen.visible, gap: 0, currentSize: .zero)
        let r = WindowGeometry.targetFrame(action: .rightThird, in: screen.visible, gap: 0, currentSize: .zero)
        #expect(l.minX == 0)
        #expect(c.minX == l.maxX)
        #expect(r.minX == c.maxX)
        #expect(r.maxX == 1000)
    }

    @Test func centerNeverExceedsTheUsableArea() {
        let frame = WindowGeometry.targetFrame(action: .center, in: screen.visible, gap: 8, currentSize: CGSize(width: 5000, height: 100))
        #expect(frame.width == 984)
        #expect(frame.height == 100)
        #expect(screen.visible.insetBy(dx: 8, dy: 8).contains(frame))
    }

    @Test func displayMoveKeepsTheWindowOnTheTargetScreen() {
        let frame = WindowGeometry.displayMoveFrame(
            currentFrame: CGRect(x: 900, y: 700, width: 900, height: 700),
            from: screen.visible,
            to: rightScreen.visible,
            gap: 8
        )
        #expect(frame.width == 784)
        #expect(frame.height == 584)
        #expect(rightScreen.visible.contains(frame))
    }

    @Test func screenIndexUsesCenterThenOverlap() {
        let screens = [screen, rightScreen]
        #expect(WindowGeometry.screenIndex(for: CGRect(x: 1100, y: 100, width: 100, height: 100), in: screens) == 1)
        // Center is off every screen; most of the window is on the right one.
        #expect(WindowGeometry.screenIndex(for: CGRect(x: 950, y: 500, width: 300, height: 400), in: screens) == 1)
        #expect(WindowGeometry.screenIndex(for: CGRect(x: 5000, y: 5000, width: 10, height: 10), in: screens) == 0)
        #expect(WindowGeometry.screenIndex(for: .zero, in: []) == 0)
    }

    @Test func screenRectsFlipToTopLeftOrigin() {
        let rects = WindowGeometry.screenRects([
            (frame: CGRect(x: 0, y: 0, width: 1000, height: 800), visibleFrame: CGRect(x: 0, y: 0, width: 1000, height: 775)),
            (frame: CGRect(x: 1000, y: 200, width: 800, height: 600), visibleFrame: CGRect(x: 1000, y: 200, width: 800, height: 600))
        ])
        #expect(rects[0] == screen)
        #expect(rects[1] == rightScreen)
        #expect(WindowGeometry.screenRects([]).isEmpty)
    }

    /// W6: a hand-edited gap never reaches Int() or the frame math out of range.
    @Test func gapIsClamped() {
        #expect(WindowGeometry.gap(1e30) == 24)
        #expect(WindowGeometry.gap(-5) == 0)
        #expect(WindowGeometry.gap(.nan) == 8)
        #expect(WindowGeometry.gap(.infinity) == 24)
        #expect(WindowGeometry.gap(10) == 10)
    }

    @Test func writableFrameRoundsAndRejectsNonFinite() {
        let target = WindowGeometry.writable(CGRect(x: 10.4, y: 20.6, width: 50, height: 30))
        #expect(target?.origin == CGPoint(x: 10, y: 21))
        #expect(target?.size == CGSize(width: 100, height: 80))
        #expect(WindowGeometry.writable(CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10)) == nil)
        #expect(WindowGeometry.writable(CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 10)) == nil)
    }

    @Test func edgeZones() {
        let visible = CGRect(x: 0, y: 0, width: 1200, height: 800)
        #expect(WindowGeometry.edgeSnapZone(cursor: CGPoint(x: 2, y: 400), visibleFrame: visible) == .leftHalf)
        #expect(WindowGeometry.edgeSnapZone(cursor: CGPoint(x: 1198, y: 400), visibleFrame: visible) == .rightHalf)
        #expect(WindowGeometry.edgeSnapZone(cursor: CGPoint(x: 600, y: 799), visibleFrame: visible) == .maximize)
        #expect(WindowGeometry.edgeSnapZone(cursor: CGPoint(x: 2, y: 790), visibleFrame: visible) == .topLeftQuarter)
        #expect(WindowGeometry.edgeSnapZone(cursor: CGPoint(x: 1190, y: 5), visibleFrame: visible) == .bottomRightQuarter)
        #expect(WindowGeometry.edgeSnapZone(cursor: CGPoint(x: 300, y: 2), visibleFrame: visible) == .leftThird)
        #expect(WindowGeometry.edgeSnapZone(cursor: CGPoint(x: 600, y: 2), visibleFrame: visible) == .centerThird)
        #expect(WindowGeometry.edgeSnapZone(cursor: CGPoint(x: 900, y: 2), visibleFrame: visible) == .rightThird)
        #expect(WindowGeometry.edgeSnapZone(cursor: CGPoint(x: 600, y: 400), visibleFrame: visible) == nil)
    }

    @Test func dragDetection() {
        let start = CGRect(x: 100, y: 100, width: 400, height: 300)
        #expect(WindowGeometry.isWindowDrag(start: start, current: start.offsetBy(dx: 10, dy: 0)))
        #expect(!WindowGeometry.isWindowDrag(start: start, current: start.offsetBy(dx: 3, dy: 3)))
        #expect(!WindowGeometry.isWindowDrag(start: start, current: CGRect(x: 90, y: 100, width: 410, height: 300)))

        let frame = CGRect(x: 100, y: 100, width: 400, height: 300)
        #expect(WindowGeometry.grabZone(mouse: CGPoint(x: 200, y: 110), frame: frame) == (true, true))
        #expect(WindowGeometry.grabZone(mouse: CGPoint(x: 200, y: 300), frame: frame) == (true, false))
        #expect(WindowGeometry.grabZone(mouse: CGPoint(x: 50, y: 110), frame: frame) == (false, false))
    }

    @Test func layoutRoundTrip() {
        let frame = CGRect(x: 1100, y: 60, width: 400, height: 300)
        let spec = WindowGeometry.layoutSpec(frame: frame, screens: [screen, rightScreen], bundleID: "a.b", appName: "B")
        #expect(spec?.screenIndex == 1)
        let back = spec.flatMap { WindowGeometry.layoutFrame($0, screens: [screen, rightScreen]) }
        #expect(back.map { WindowGeometry.approximatelyEqual($0, frame, tolerance: 0.001) } == true)
    }

    @Test func layoutOnAMissingScreenFallsBackToTheLastOne() {
        let spec = WorkspaceWindowSpec(bundleID: "a.b", appName: "B", screenIndex: 7, xRatio: 0, yRatio: 0, widthRatio: 0.5, heightRatio: 0.5)
        #expect(WindowGeometry.layoutFrame(spec, screens: [screen])?.origin == screen.visible.origin)
        #expect(WindowGeometry.layoutFrame(spec, screens: []) == nil)
        #expect(WindowGeometry.layoutSpec(frame: .zero, screens: [], bundleID: "a", appName: "a") == nil)
    }

    @Test func restoreGroupsUseTheFirstLaunchedProcessAndPresetOrder() {
        let pids = WindowGeometry.pidByBundle([
            (bundleID: "b.app", pid: 300),
            (bundleID: "a.app", pid: 200),
            (bundleID: "b.app", pid: 120),
            (bundleID: nil, pid: 50),
            (bundleID: "c.app", pid: -1)
        ])
        #expect(pids == ["a.app": 200, "b.app": 120])

        func spec(_ bundle: String) -> WorkspaceWindowSpec {
            WorkspaceWindowSpec(bundleID: bundle, appName: bundle, screenIndex: 0, xRatio: 0, yRatio: 0, widthRatio: 1, heightRatio: 1)
        }
        let groups = WindowGeometry.restoreGroups([spec("b.app"), spec("c.app"), spec("a.app"), spec("b.app")], pidByBundle: pids)
        #expect(groups.map(\.pid) == [120, 200])
        #expect(groups.map(\.specs.count) == [2, 1])
    }
}

struct SnapMemoryTests {
    private let current = CGRect(x: 300, y: 300, width: 400, height: 300)

    private func plan(
        _ memory: inout SnapMemory,
        _ action: WindowSnapAction,
        frame: CGRect? = nil,
        cycling: Bool = true,
        screens: [ScreenRect] = [screen],
        now: Double
    ) -> SnapMemory.Plan {
        memory.plan(
            action: action,
            key: 42,
            pid: 7,
            currentFrame: frame ?? current,
            cyclingEnabled: cycling,
            screens: screens,
            explicitScreenIndex: nil,
            gap: 8,
            now: now
        )
    }

    /// Applies a plan the way the AX path does: record where the window ended up.
    private func snap(_ memory: inout SnapMemory, _ action: WindowSnapAction, cycling: Bool = true, now: Double) -> WindowSnapAction? {
        guard case .move(let frame, let effective) = plan(&memory, action, cycling: cycling, now: now) else { return nil }
        memory.record(requested: action, effective: effective, key: 42, pid: 7, appliedFrame: frame, cyclingEnabled: cycling, now: now)
        return effective
    }

    @Test func repeatedHalfShortcutCycles() {
        var memory = SnapMemory()
        #expect(snap(&memory, .leftHalf, now: 0) == .leftHalf)
        #expect(snap(&memory, .leftHalf, now: 1) == .leftTwoThirds)
        #expect(snap(&memory, .leftHalf, now: 2) == .leftThird)
        #expect(snap(&memory, .leftHalf, now: 3) == .leftHalf)
    }

    @Test func repeatedQuarterShortcutReachesTheSixth() {
        var memory = SnapMemory()
        #expect(snap(&memory, .topRightQuarter, now: 0) == .topRightQuarter)
        #expect(snap(&memory, .topRightQuarter, now: 1) == .topRightSixth)
        #expect(snap(&memory, .topRightQuarter, now: 2) == .topRightQuarter)
    }

    @Test func cycleRestartsAfterAPauseWhenTheWindowMoved() {
        var memory = SnapMemory()
        _ = snap(&memory, .leftHalf, now: 0)
        // Long after, and the window is no longer where the last step put it.
        guard case .move(_, let effective) = plan(&memory, .leftHalf, now: 100) else {
            Issue.record("expected a move")
            return
        }
        #expect(effective == .leftHalf)
    }

    @Test func cycleContinuesAfterAPauseWhileStillAligned() {
        var memory = SnapMemory()
        guard case .move(let applied, _) = plan(&memory, .leftHalf, now: 0) else {
            Issue.record("expected a move")
            return
        }
        memory.record(requested: .leftHalf, effective: .leftHalf, key: 42, pid: 7, appliedFrame: applied, cyclingEnabled: true, now: 0)
        guard case .move(_, let effective) = plan(&memory, .leftHalf, frame: applied, now: 100) else {
            Issue.record("expected a move")
            return
        }
        #expect(effective == .leftTwoThirds)
    }

    @Test func otherShortcutOrCyclingOffDoesNotCycle() {
        var memory = SnapMemory()
        _ = snap(&memory, .leftHalf, now: 0)
        #expect(snap(&memory, .rightHalf, now: 0.5) == .rightHalf)
        #expect(snap(&memory, .leftHalf, cycling: false, now: 1) == .leftHalf)
        #expect(snap(&memory, .leftHalf, cycling: false, now: 1.5) == .leftHalf)
    }

    @Test func restoreReturnsTheFrameBeforeTheFirstSnap() {
        var memory = SnapMemory()
        _ = snap(&memory, .leftHalf, now: 0)
        _ = plan(&memory, .maximize, frame: CGRect(x: 0, y: 0, width: 10, height: 10), now: 1)
        #expect(plan(&memory, .restore, now: 2) == .restore(current))
        #expect(plan(&memory, .restore, now: 3) == .none)
        #expect(memory.cycles.isEmpty)
    }

    @Test func nextDisplayNeedsTwoScreens() {
        var memory = SnapMemory()
        #expect(plan(&memory, .nextDisplay, now: 0) == .none)
        guard case .move(let frame, .nextDisplay) = plan(&memory, .nextDisplay, screens: [screen, rightScreen], now: 1) else {
            Issue.record("expected a move to the next display")
            return
        }
        #expect(rightScreen.visible.contains(frame))
        #expect(plan(&memory, .leftHalf, screens: [], now: 2) == .none)
    }

    /// W7: state of closed windows and quit apps does not pile up.
    @Test func pruneKeepsOnlyLiveWindowsAndRunningPidKeys() {
        var memory = SnapMemory()
        let pidKey = UInt32(bitPattern: Int32(9))
        for (key, pid) in [(UInt32(100), pid_t(7)), (101, 7), (pidKey, 9)] {
            _ = memory.plan(action: .leftHalf, key: key, pid: pid, currentFrame: current, cyclingEnabled: true,
                            screens: [screen], explicitScreenIndex: nil, gap: 8, now: 0)
            memory.record(requested: .leftHalf, effective: .leftHalf, key: key, pid: pid, appliedFrame: current, cyclingEnabled: true, now: 0)
        }
        memory.prune(liveWindowIDs: [101], livePIDs: [9])
        #expect(Set(memory.restoreFrames.keys) == [101, pidKey])
        #expect(Set(memory.cycles.keys) == [101, pidKey])
        memory.prune(liveWindowIDs: [101], livePIDs: [])
        #expect(Set(memory.restoreFrames.keys) == [101])
        memory.forget(pid: 7)
        #expect(memory.restoreFrames.isEmpty)
        #expect(memory.cycles.isEmpty)
    }

    @Test func entriesAreBounded() {
        var memory = SnapMemory()
        for key in 0..<(SnapMemory.maxEntries + 10) {
            _ = memory.plan(action: .maximize, key: UInt32(key + 1000), pid: 7, currentFrame: current, cyclingEnabled: true,
                            screens: [screen], explicitScreenIndex: nil, gap: 8, now: Double(key))
        }
        #expect(memory.restoreFrames.count == SnapMemory.maxEntries)
        #expect(memory.restoreFrames[1000] == nil)
    }
}

struct WindowManagerConfigTests {
    @Test func sanitizesHandEditedNumbers() {
        var config = WindowManagerConfig()
        config.gap = .nan
        config.savedLayouts = [WorkspaceLayoutPreset(name: "x", windows: [
            WorkspaceWindowSpec(bundleID: "a", appName: "a", screenIndex: -3, xRatio: .nan, yRatio: .infinity, widthRatio: -1, heightRatio: 1e9)
        ])]
        let clean = config.sanitized()
        #expect(clean.gap == WindowManagerConfig.defaultGap)
        let spec = clean.savedLayouts[0].windows[0]
        #expect(spec.screenIndex == 0)
        #expect(spec.xRatio == 0)
        #expect(spec.yRatio == 4)
        #expect(spec.widthRatio == 0)
        #expect(spec.heightRatio == 4)
    }

    @Test func decodesLenientlyAndClampsTheGap() {
        let goodPreset: JSONValue = .object([
            "id": .string("p1"),
            "name": .string("Desk"),
            "createdAt": .number(0),
            "windows": .array([])
        ])
        let badPreset: JSONValue = .object(["name": .number(3)])
        let config = LenientConfigDecoder.decode(
            WindowManagerConfig.self,
            from: [
                "gap": .number(1e30),
                "snapOnDrag": .bool(true),
                "savedLayouts": .array([badPreset, goodPreset])
            ],
            default: WindowManagerConfig()
        ).sanitized()
        #expect(config.gap == 24)
        #expect(config.snapOnDrag)
        #expect(config.repeatedHotkeyCycling)
        #expect(config.savedLayouts.map(\.name) == ["Desk"])
    }

    @Test func exclusionsAreTrimmedSortedAndUnique() {
        var config = WindowManagerConfig()
        let added = [
            config.addExcludedBundleID("  com.b  "),
            config.addExcludedBundleID("com.a"),
            config.addExcludedBundleID("com.a"),
            config.addExcludedBundleID("   ")
        ]
        #expect(added == [true, true, false, false])
        #expect(config.excludedBundleIDs == ["com.a", "com.b"])
    }
}

struct SnapRegionTests {
    @Test func regionsMatchTheActionsNames() {
        #expect(WindowSnapAction.leftHalf.region == CGRect(x: 0, y: 0, width: 0.5, height: 1))
        #expect(WindowSnapAction.bottomRightQuarter.region == CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5))
        #expect(WindowSnapAction.maximize.region == CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    @Test func everyRegionStaysOnTheScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1, height: 1)
        for action in WindowSnapAction.allCases {
            guard let region = action.region else { continue }
            #expect(screen.contains(region) && !region.isEmpty, "\(action)")
        }
    }

    /// Where these put a window depends on where it was, so there is nothing to draw.
    @Test func relativeActionsHaveNoRegion() {
        for action in [WindowSnapAction.center, .restore, .nextDisplay, .previousDisplay] {
            #expect(action.region == nil)
        }
    }
}
