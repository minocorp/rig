import AppKit
@preconcurrency import ApplicationServices
import CoreKit
import os

struct SnapSettings: Sendable {
    let gap: CGFloat
    let cyclingEnabled: Bool
}

struct LayoutApp: Sendable {
    let pid: pid_t
    let bundleID: String
    let appName: String
}

struct DragCaptureSnapshot: Sendable, Equatable {
    let pid: pid_t
    let windowKey: UInt32
    let startFrame: CGRect
    let titlebarHit: Bool
}

/// Window Manager's Accessibility work. Every function runs on the module's AX queue
/// through `rt.ax.perform`, so every element, including focused windows and hit-test
/// results, carries the client's messaging timeout (W4).
enum WindowManagerAX {
    private static let enhancedUserInterface = "AXEnhancedUserInterface"

    static func focusedWindow(_ session: AXSession, of app: AXRef) -> AXRef? {
        session.element(app, kAXFocusedWindowAttribute).value
    }

    /// Snaps the focused window of `pid`. Gives up at the first read that fails, so a hung
    /// app costs one messaging timeout.
    static func snap(
        _ session: AXSession,
        pid: pid_t,
        action: WindowSnapAction,
        settings: SnapSettings,
        screens: [ScreenRect],
        explicitScreenIndex: Int?,
        memory: OSAllocatedUnfairLock<SnapMemory>
    ) {
        let app = session.application(pid)
        guard let window = focusedWindow(session, of: app),
              case .value(let current) = session.frame(window) else {
            return
        }
        let key = SnapMemory.key(windowID: session.windowID(window), pid: pid)
        let now = CFAbsoluteTimeGetCurrent()
        let plan = memory.withLock {
            $0.plan(
                action: action,
                key: key,
                pid: pid,
                currentFrame: current,
                cyclingEnabled: settings.cyclingEnabled,
                screens: screens,
                explicitScreenIndex: explicitScreenIndex,
                gap: settings.gap,
                now: now
            )
        }
        switch plan {
        case .none:
            return
        case .restore(let frame):
            withEnhancedUISuspended(session, app: app) {
                writeFrame(session, window, frame)
            }
        case .move(let target, let effective):
            withEnhancedUISuspended(session, app: app) {
                writeFrame(session, window, target)
            }
            let final = session.frame(window).value ?? target
            let recordedAt = CFAbsoluteTimeGetCurrent()
            memory.withLock {
                $0.record(
                    requested: action,
                    effective: effective,
                    key: key,
                    pid: pid,
                    appliedFrame: final,
                    cyclingEnabled: settings.cyclingEnabled,
                    now: recordedAt
                )
            }
        }
    }

    /// Apps with enhanced UI (VoiceOver support) animate and fight frame changes, so it is
    /// turned off while writing and always turned back on. Callers use a session without
    /// a deadline, so the restore is never skipped.
    static func withEnhancedUISuspended(_ session: AXSession, app: AXRef, _ body: () -> Void) {
        let wasEnhanced = session.bool(app, enhancedUserInterface).value == true
        if wasEnhanced {
            session.set(app, enhancedUserInterface, kCFBooleanFalse)
        }
        defer {
            if wasEnhanced {
                session.set(app, enhancedUserInterface, kCFBooleanTrue)
            }
        }
        body()
    }

    /// Position, size, then position again: some apps clamp the size to the old position.
    static func writeFrame(_ session: AXSession, _ window: AXRef, _ frame: CGRect) {
        guard let target = WindowGeometry.writable(frame) else { return }
        session.setPosition(window, target.origin)
        session.setSize(window, target.size)
        session.setPosition(window, target.origin)
    }

    // MARK: Layouts

    /// Positions of the visible standard windows of `apps`, relative to their screens.
    /// Stops at the session deadline; a window read across it is dropped.
    static func captureLayout(_ session: AXSession, apps: [LayoutApp], screens: [ScreenRect]) -> [WorkspaceWindowSpec] {
        var specs: [WorkspaceWindowSpec] = []
        apps: for app in apps {
            guard !session.isPastDeadline else { break }
            guard case .value(let windows) = session.windows(app.pid) else { continue }
            for window in windows {
                if let role = session.string(window, kAXRoleAttribute).value, role != (kAXWindowRole as String) {
                    continue
                }
                if session.bool(window, kAXMinimizedAttribute).value == true {
                    continue
                }
                let frame = session.frame(window).value
                if session.isPastDeadline {
                    break apps
                }
                guard let frame, frame.width >= 80, frame.height >= 80,
                      let spec = WindowGeometry.layoutSpec(frame: frame, screens: screens, bundleID: app.bundleID, appName: app.appName) else {
                    continue
                }
                specs.append(spec)
            }
        }
        return specs
    }

    /// Moves windows back to a saved layout. No new app is started after `deadline`; an
    /// app already started is finished so its enhanced UI is restored. Returns how many
    /// windows were placed.
    static func restoreLayout(
        _ session: AXSession,
        groups: [(pid: pid_t, specs: [WorkspaceWindowSpec])],
        screens: [ScreenRect],
        deadline: ContinuousClock.Instant
    ) -> Int {
        var restored = 0
        for group in groups {
            guard ContinuousClock.now < deadline else { break }
            let app = session.application(group.pid)
            guard case .value(let windows) = session.elements(app, kAXWindowsAttribute) else { continue }
            let standard = windows.filter { window in
                guard let role = session.string(window, kAXRoleAttribute).value else { return true }
                return role == (kAXWindowRole as String)
            }
            withEnhancedUISuspended(session, app: app) {
                for (window, spec) in zip(standard, group.specs) {
                    guard let target = WindowGeometry.layoutFrame(spec, screens: screens) else { continue }
                    session.set(window, kAXMinimizedAttribute, kCFBooleanFalse)
                    writeFrame(session, window, target)
                    session.perform(window, kAXRaiseAction)
                    restored += 1
                }
            }
        }
        return restored
    }

    // MARK: Dragging

    /// What the mouse-down hit in the focused window: the title bar, or content that
    /// does not move the window (text, scroll areas).
    static func probeDragStart(
        _ session: AXSession,
        pid: pid_t,
        mouse: CGPoint,
        modifierWindowDrag: Bool
    ) -> DragCaptureSnapshot? {
        let app = session.application(pid)
        guard let window = focusedWindow(session, of: app),
              case .value(let frame) = session.frame(window) else {
            return nil
        }
        let key = SnapMemory.key(windowID: session.windowID(window), pid: pid)
        let zone = WindowGeometry.grabZone(mouse: mouse, frame: frame)

        var hitContent = false
        if !modifierWindowDrag && zone.inWindowColumns && !zone.inTitleBar,
           case .value(let hit) = session.hitTestElement(in: app, at: mouse),
           case .value(let role) = session.string(hit, kAXRoleAttribute) {
            hitContent = WindowGeometry.nonDraggableRoles.contains(role)
        }
        return DragCaptureSnapshot(
            pid: pid,
            windowKey: key,
            startFrame: frame,
            titlebarHit: modifierWindowDrag || zone.inTitleBar || !hitContent
        )
    }

    /// Whether the window from `snapshot` has moved without resizing since the mouse-down.
    static func windowIsBeingDragged(_ session: AXSession, snapshot: DragCaptureSnapshot) -> Bool {
        let app = session.application(snapshot.pid)
        guard let window = focusedWindow(session, of: app),
              case .value(let current) = session.frame(window) else {
            return false
        }
        return WindowGeometry.isWindowDrag(start: snapshot.startFrame, current: current)
    }
}

enum WindowServer {
    /// Every window the window server knows, on any Space. Nil when the list could not be
    /// read, so callers never prune against an empty answer.
    static func liveWindowIDs() -> Set<UInt32>? {
        guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        var ids = Set<UInt32>()
        for info in list {
            if let number = info[kCGWindowNumber as String] as? UInt32 {
                ids.insert(number)
            }
        }
        return ids
    }
}
