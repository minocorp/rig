import AppKit
import ApplicationServices
import CoreGraphics
import CoreKit

/// A regular app the switcher may list, captured on the main actor at Option+Tab.
struct SwitcherApp: Sendable, Equatable {
    let pid: pid_t
    let name: String
    let lastActivated: CFAbsoluteTime
}

/// The fields windows are sorted by (§ ordering below), kept apart from AX handles so the
/// order can be tested without Accessibility.
struct SwitcherOrderKey: Sendable, Equatable {
    var isMinimized: Bool
    var isOnScreen: Bool
    var zOrderRank: Int
    var windowLastFocused: CFAbsoluteTime
    var appLastActivated: CFAbsoluteTime
    var appName: String
}

struct CollectedWindow: Sendable {
    let id: String
    let windowID: CGWindowID?
    let pid: pid_t
    let appName: String
    let title: String
    let ref: AXRef
    let order: SwitcherOrderKey

    var isMinimized: Bool { order.isMinimized }
}

struct SwitcherCollection: Sendable {
    var windows: [CollectedWindow] = []
    /// Apps whose window list could not be read (hung, or not answering in time).
    var failedApps = 0
    /// Apps not visited because the collection ran out of time (W8).
    var skippedApps = 0
    var hitDeadline = false
    var screenCaptureAllowed = false
}

struct SwitcherCollectOptions: Sendable {
    var currentSpaceOnly: Bool
    var showMinimized: Bool
    var wantThumbnails: Bool
}

/// Window collection for the switcher. Runs on the module's AX queue through `rt.ax`, so
/// every element carries the client's messaging timeout (W4) and the whole walk stops at
/// the session deadline (W8). Pure decisions are separate functions so they can be tested.
enum SwitcherWindowCollector {
    /// The whole collection gives up after this long. Apps are visited most recently used
    /// first, so a hung app late in the list cannot hide the windows the user wants.
    static let deadline: Duration = .milliseconds(1000)

    static let minimumSize = CGSize(width: 60, height: 40)

    static func collect(
        session: AXSession,
        apps: [SwitcherApp],
        options: SwitcherCollectOptions,
        windowLastFocused: [CGWindowID: CFAbsoluteTime]
    ) -> SwitcherCollection {
        var result = SwitcherCollection()
        if options.wantThumbnails {
            result.screenCaptureAllowed = CGPreflightScreenCaptureAccess()
        }
        let zOrder = onScreenZOrder()
        let ordered = visitOrder(apps)

        apps: for (appIndex, app) in ordered.enumerated() {
            if session.isPastDeadline {
                result.hitDeadline = true
                result.skippedApps = ordered.count - appIndex
                break
            }
            guard case .value(let windows) = session.windows(app.pid) else {
                result.failedApps += 1
                continue
            }
            for (index, window) in windows.enumerated() {
                let item = read(
                    window,
                    index: index,
                    app: app,
                    session: session,
                    options: options,
                    zOrder: zOrder,
                    windowLastFocused: windowLastFocused
                )
                // A window read across the deadline may be missing attributes; drop it
                // rather than list it with guessed values.
                if session.isPastDeadline {
                    result.hitDeadline = true
                    result.skippedApps = ordered.count - appIndex - 1
                    break apps
                }
                if let item {
                    result.windows.append(item)
                }
            }
        }
        result.windows.sort { isOrderedBefore($0.order, $1.order) }
        return result
    }

    private static func read(
        _ window: AXRef,
        index: Int,
        app: SwitcherApp,
        session: AXSession,
        options: SwitcherCollectOptions,
        zOrder: [CGWindowID: Int],
        windowLastFocused: [CGWindowID: CFAbsoluteTime]
    ) -> CollectedWindow? {
        guard isSwitchable(role: session.string(window, kAXRoleAttribute).value,
                           subrole: session.string(window, kAXSubroleAttribute).value) else {
            return nil
        }
        let isMinimized = session.bool(window, kAXMinimizedAttribute).value ?? false
        if isMinimized && !options.showMinimized {
            return nil
        }
        if let size = session.size(window).value, isTooSmall(size) {
            return nil
        }
        let windowID = session.windowID(window)
        let zRank = windowID.flatMap { zOrder[$0] }
        let isOnScreen = zRank != nil && !isMinimized
        if options.currentSpaceOnly && !isOnScreen {
            return nil
        }
        let title = displayTitle(session.string(window, kAXTitleAttribute).value, appName: app.name)
        let idPart = windowID.map { Int($0) } ?? index
        return CollectedWindow(
            id: "\(app.pid)-\(idPart)-\(index)",
            windowID: windowID,
            pid: app.pid,
            appName: app.name,
            title: title,
            ref: window,
            order: SwitcherOrderKey(
                isMinimized: isMinimized,
                isOnScreen: isOnScreen,
                zOrderRank: zRank ?? Int.max,
                windowLastFocused: windowID.flatMap { windowLastFocused[$0] } ?? 0,
                appLastActivated: app.lastActivated,
                appName: app.name
            )
        )
    }

    // MARK: Pure decisions

    /// Apps most recently activated first; ties keep their given order.
    static func visitOrder(_ apps: [SwitcherApp]) -> [SwitcherApp] {
        apps.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.lastActivated != rhs.element.lastActivated {
                    return lhs.element.lastActivated > rhs.element.lastActivated
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    /// Standard windows and dialogs. An attribute that cannot be read does not exclude the
    /// window: some apps do not report a role or subrole for real windows.
    static func isSwitchable(role: String?, subrole: String?) -> Bool {
        if let role, role != (kAXWindowRole as String) {
            return false
        }
        if let subrole,
           subrole != (kAXStandardWindowSubrole as String),
           subrole != (kAXDialogSubrole as String) {
            return false
        }
        return true
    }

    static func isTooSmall(_ size: CGSize) -> Bool {
        size.width < minimumSize.width || size.height < minimumSize.height
    }

    static func displayTitle(_ raw: String?, appName: String) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? appName : trimmed
    }

    /// Visible windows first, then on-screen windows front to back, then most recently
    /// focused window, most recently activated app, and app name.
    static func isOrderedBefore(_ a: SwitcherOrderKey, _ b: SwitcherOrderKey) -> Bool {
        if a.isMinimized != b.isMinimized {
            return !a.isMinimized
        }
        if a.isOnScreen != b.isOnScreen {
            return a.isOnScreen
        }
        if a.isOnScreen && b.isOnScreen && a.zOrderRank != b.zOrderRank {
            return a.zOrderRank < b.zOrderRank
        }
        if a.windowLastFocused != b.windowLastFocused {
            return a.windowLastFocused > b.windowLastFocused
        }
        if a.appLastActivated != b.appLastActivated {
            return a.appLastActivated > b.appLastActivated
        }
        return a.appName.localizedCaseInsensitiveCompare(b.appName) == .orderedAscending
    }

    /// The selection after `steps` presses (negative for reverse) in a list of `count`.
    static func selectionIndex(steps: Int, count: Int) -> Int {
        guard count > 1 else { return 0 }
        return ((steps % count) + count) % count
    }

    // MARK: Window server

    /// Front-to-back rank of normal-layer windows on the current Space.
    static func onScreenZOrder() -> [CGWindowID: Int] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else {
            return [:]
        }
        var ranks: [CGWindowID: Int] = [:]
        var rank = 0
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let number = info[kCGWindowNumber as String] as? UInt32 else {
                continue
            }
            let id = CGWindowID(number)
            if ranks[id] == nil {
                ranks[id] = rank
                rank += 1
            }
        }
        return ranks
    }

    /// Every window the window server knows, on any Space, minimized or not. Nil when the
    /// list could not be read, so callers never prune against an empty answer.
    static func liveWindowIDs() -> Set<CGWindowID>? {
        guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        var ids = Set<CGWindowID>()
        for info in list {
            if let number = info[kCGWindowNumber as String] as? UInt32 {
                ids.insert(CGWindowID(number))
            }
        }
        return ids
    }
}
