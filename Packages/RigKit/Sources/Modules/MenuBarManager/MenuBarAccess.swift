import AppKit
import ApplicationServices
import CoreKit
import PlatformCBridge

/// One status item, read from the app that owns it.
public struct MenuBarExtraItem: Identifiable, Hashable, Sendable {
    public let ownerPID: pid_t
    public let ownerName: String
    public let bundleIdentifier: String?
    public let title: String
    /// Accessibility identifier, such as `com.apple.menuextra.clock`.
    public let identifier: String?
    /// Child indices from the owning app's `AXExtrasMenuBar` down to the item.
    public let path: [Int]
    /// Global frame with a top-left origin, the space Accessibility and CGEvent use.
    public let frame: CGRect
    public var isHidden: Bool = false
    public var isBehindNotch: Bool = false

    public var id: String { "\(ownerPID):" + path.map(String.init).joined(separator: ".") }

    /// macOS 27 draws its own items (clock, Control Center) in MenuBarAgent. They are kept
    /// by system item number, not by bundle, so they never hide.
    public var isSystemItem: Bool { bundleIdentifier == MenuBarAccessibility.menuBarAgentBundleIdentifier }

    public var isClock: Bool { identifier == "com.apple.menuextra.clock" }

    public var subtitle: String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.caseInsensitiveCompare(ownerName) == .orderedSame {
            return nil
        }
        return trimmed
    }
}

/// How Rig hides the icons left of its divider on the running macOS.
public enum MenuBarHidingMethod: Sendable, Equatable {
    /// macOS 26: the divider grows until the icons to its left are pushed off the screen.
    case statusItemLength
    /// macOS 27 and later: MenuBarAgent removes a divider that grows past the screen, so
    /// Rig asks MenuBarClientCore to keep only the apps right of the divider instead.
    case appVisibility
    /// macOS 27 and later with Rig outside /Applications: macOS would hide Rig's own icons
    /// too, leaving nothing to click to show them again.
    case needsApplicationsFolder
    /// macOS 27 and later without MenuBarClientCore: nothing can hide icons.
    case unavailable

    public var canHide: Bool {
        self == .statusItemLength || self == .appVisibility
    }

    public static var current: MenuBarHidingMethod {
        if #available(macOS 27, *) {
            guard RigMenuBarVisibilityIsAvailable() else { return .unavailable }
            return isInApplicationsFolder(Bundle.main.bundleURL) ? .appVisibility : .needsApplicationsFolder
        }
        return .statusItemLength
    }

    /// macOS 27 matches the allow list only for apps it knows by bundle identifier, which
    /// it does for apps in /Applications and folders inside it (Setapp's, say), not for
    /// ~/Applications, Downloads or a build folder. Run from those, the app's own icons hide
    /// with the rest (VM check on 27.2; Hidden Bar measured the same).
    public static func isInApplicationsFolder(
        _ bundleURL: URL,
        applicationFolders: [URL] = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask)
    ) -> Bool {
        let path = bundleURL.resolvingSymlinksInPath().standardizedFileURL.path
        return applicationFolders.contains { folder in
            path.hasPrefix(folder.resolvingSymlinksInPath().standardizedFileURL.path + "/")
        }
    }
}

/// Which apps stay in the menu bar while icons are hidden with `appVisibility`.
public enum MenuBarVisibilityPlan {
    /// System item numbers to keep. On macOS 27.2 the clock is 2 and Control Center is 8;
    /// numbers no item uses are ignored, so the whole range keeps every system item.
    public static let allSystemItems: [Int] = Array(0..<256)

    /// An app stays visible when any of its items is right of the divider. An app that
    /// stayed visible last time and has no item left of the divider now (for example
    /// because it launched after Rig) stays visible too. Rig itself always stays.
    public static func visibleApps(
        items: [MenuBarExtraItem],
        dividerMidX: CGFloat,
        previouslyVisible: Set<String>,
        ownBundleIdentifier: String?
    ) -> Set<String> {
        var right = Set<String>()
        var left = Set<String>()
        for item in items where !item.isSystemItem {
            guard let bundle = item.bundleIdentifier else { continue }
            if item.frame.midX > dividerMidX {
                right.insert(bundle)
            } else {
                left.insert(bundle)
            }
        }
        let movedLeft = left.subtracting(right)
        var visible = right.union(previouslyVisible.subtracting(movedLeft))
        if let ownBundleIdentifier {
            visible.insert(ownBundleIdentifier)
        }
        return visible
    }
}

/// Finds the status item to press again after a scan (M12). The path from the scan is
/// tried first; when the element there has another title, the app rebuilt its items, so
/// the same title is looked for instead. When the item has a title and nothing carries
/// it any more, there is no match: pressing whatever sits at the old index would press
/// another item. Only an item without any title falls back to its index.
enum MenuBarItemMatch {
    static func resolve<Node>(
        path: [Int],
        title: String,
        top: [Node],
        children: (Node) -> [Node],
        titleOf: (Node) -> String
    ) -> Node? {
        var found: Node?
        var level = top
        for (depth, index) in path.enumerated() {
            guard index >= 0, index < level.count else { found = nil; break }
            found = level[index]
            if depth < path.count - 1 {
                level = children(level[index])
            }
        }
        if let found, titleOf(found) == title {
            return found
        }
        guard !title.isEmpty else { return found }
        for element in top {
            if titleOf(element) == title { return element }
            if let match = children(element).first(where: { titleOf($0) == title }) {
                return match
            }
        }
        return nil
    }
}

/// What one app answered during a scan.
enum MenuBarAppScan: Sendable, Equatable {
    case items([MenuBarExtraItem])
    /// The app answered and has no status items.
    case noItems
    /// The app did not answer in time.
    case unresponsive
    /// Not asked: the scan ran out of time, or the app is backing off.
    case skipped
}

/// Keeps scans short (M11). An app that did not answer is skipped for a while with
/// back-off (5 s, 15 s, 1 min, 5 min), and its last known items stand in for it; so does
/// every app the scan's deadline cut off. A collapse or a search then never waits on
/// the same hung app twice in a row.
struct MenuBarScanCache {
    struct Entry: Equatable {
        var items: [MenuBarExtraItem] = []
        var failures = 0
        var retryAt: Double = 0
    }

    static let backoff: [Double] = [5, 15, 60, 300]

    private(set) var entries: [pid_t: Entry] = [:]

    /// Apps still backing off at `now`.
    func pidsToSkip(now: Double) -> Set<pid_t> {
        Set(entries.compactMap { pid, entry in entry.failures > 0 && entry.retryAt > now ? pid : nil })
    }

    /// Records a scan and returns every item to use: fresh ones, and cached ones for apps
    /// that were skipped or did not answer. Apps no longer running are forgotten.
    mutating func merge(_ outcomes: [pid_t: MenuBarAppScan], alive: Set<pid_t>, now: Double) -> [MenuBarExtraItem] {
        entries = entries.filter { alive.contains($0.key) }
        var result: [MenuBarExtraItem] = []
        for pid in alive.sorted() {
            var entry = entries[pid] ?? Entry()
            switch outcomes[pid] ?? .skipped {
            case .items(let items):
                entry = Entry(items: items)
            case .noItems:
                entry = Entry()
            case .unresponsive:
                let step = Self.backoff[min(entry.failures, Self.backoff.count - 1)]
                entry.failures += 1
                entry.retryAt = now + step
            case .skipped:
                break
            }
            entries[pid] = entry
            result.append(contentsOf: entry.items)
        }
        return result
    }
}

/// Reads and presses status items through the apps that own them.
///
/// CGWindowList can no longer say which app owns an item: on macOS 26 every status-item
/// window belongs to Control Center, and on macOS 27 there are no status-item windows,
/// because MenuBarAgent draws the whole bar. Each app's `AXExtrasMenuBar` still lists its
/// own items with their frames on both.
///
/// Everything here runs inside `rt.ax.perform`, on the module's AX queue, where every
/// element carries a short messaging timeout (§6.1).
enum MenuBarAccessibility {
    static let menuBarAgentBundleIdentifier = "com.apple.MenuBarAgent"

    struct RunningApp: Sendable {
        let pid: pid_t
        let name: String
        let bundleIdentifier: String?
    }

    enum PressOutcome: Sendable {
        case pressed
        case notFound
        case failed(Int32)
    }

    /// Whether Rig may read every app. From macOS 27.3 `AXIsProcessTrusted` is also true
    /// when the user allowed only some apps, so ask about all of them.
    static func canReadAllApps() -> Bool {
        RigAXIsTrustedForAllApplications()
    }

    /// Asks for Accessibility the way the settings do: the system prompt, then the pane.
    @MainActor
    static func requestAccess() {
        RigAXPromptForAllApplications()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor
    static func runningApps(excluding ownPID: pid_t) -> [RunningApp] {
        RunningApps.byPID()
            .sorted { $0.key < $1.key }
            .compactMap { pid, app in
                guard pid != ownPID, !app.isTerminated else { return nil }
                return RunningApp(
                    pid: pid,
                    name: app.localizedName ?? app.bundleIdentifier ?? String(localized: "Unknown"),
                    bundleIdentifier: app.bundleIdentifier
                )
            }
    }

    /// MenuBarAgent's pid, to notice when it restarts and drops Rig's assertion.
    @MainActor
    static func menuBarAgentPID() -> pid_t? {
        RunningApps.byPID()
            .filter { $0.value.bundleIdentifier == menuBarAgentBundleIdentifier && !$0.value.isTerminated }
            .keys.min()
    }

    /// Every app's status items. Apps in `skipping` are not asked; once the session's
    /// deadline passes, the remaining apps are not asked either.
    static func scan(_ apps: [RunningApp], skipping: Set<pid_t>, session: AXSession) -> [pid_t: MenuBarAppScan] {
        var outcomes: [pid_t: MenuBarAppScan] = [:]
        for app in apps {
            guard !skipping.contains(app.pid), !session.isPastDeadline else {
                outcomes[app.pid] = .skipped
                continue
            }
            outcomes[app.pid] = scanApp(app, session: session)
        }
        return outcomes
    }

    private static func scanApp(_ app: RunningApp, session: AXSession) -> MenuBarAppScan {
        let top: [AXRef]
        switch extrasChildren(pid: app.pid, session: session) {
        case .failed(let error):
            return error == .cannotComplete ? .unresponsive : .noItems
        case .value(let children):
            top = children
        }
        var items: [MenuBarExtraItem] = []
        for (index, element) in top.enumerated() {
            if let item = makeItem(element, app: app, path: [index], session: session) {
                items.append(item)
            } else if session.string(element, kAXRoleAttribute).value == kAXGroupRole {
                // On macOS 27 MenuBarAgent wraps each of its own items in a group.
                for (childIndex, child) in children(of: element, session: session).enumerated() {
                    if let item = makeItem(child, app: app, path: [index, childIndex], session: session) {
                        items.append(item)
                    }
                }
            }
        }
        return items.isEmpty ? .noItems : .items(items)
    }

    private static func makeItem(_ element: AXRef, app: RunningApp, path: [Int], session: AXSession) -> MenuBarExtraItem? {
        guard session.string(element, kAXRoleAttribute).value == kAXMenuBarItemRole,
              let frame = session.frame(element).value,
              frame.width > 0, frame.height > 0 else { return nil }
        let title = title(of: element, session: session)
        let isAgent = app.bundleIdentifier == menuBarAgentBundleIdentifier
        return MenuBarExtraItem(
            ownerPID: app.pid,
            // "MenuBarAgent" means nothing to people; its items are named "Clock" and so on.
            ownerName: isAgent && !title.isEmpty ? title : app.name,
            bundleIdentifier: app.bundleIdentifier,
            title: title,
            identifier: session.string(element, kAXIdentifierAttribute).value,
            path: path,
            frame: frame
        )
    }

    /// Presses one item. Opening a menu keeps the owning app busy until the menu closes,
    /// so the request reports `kAXErrorCannotComplete` although the menu opened (seen on
    /// macOS 26.6 and 27.2); that counts as pressed.
    static func press(_ item: MenuBarExtraItem, session: AXSession) -> PressOutcome {
        guard let element = resolve(item, session: session) else { return .notFound }
        let result = session.perform(element, kAXPressAction)
        switch result {
        case .success, .cannotComplete:
            return .pressed
        default:
            return .failed(result.rawValue)
        }
    }

    static func currentFrame(of item: MenuBarExtraItem, session: AXSession) -> CGRect? {
        resolve(item, session: session).flatMap { session.frame($0).value }
    }

    private static func resolve(_ item: MenuBarExtraItem, session: AXSession) -> AXRef? {
        MenuBarItemMatch.resolve(
            path: item.path,
            title: item.title,
            top: extrasChildren(pid: item.ownerPID, session: session).value ?? [],
            children: { children(of: $0, session: session) },
            titleOf: { title(of: $0, session: session) }
        )
    }

    private static func children(of element: AXRef, session: AXSession) -> [AXRef] {
        session.elements(element, kAXChildrenAttribute).value ?? []
    }

    private static func extrasChildren(pid: pid_t, session: AXSession) -> AXRead<[AXRef]> {
        session.element(session.application(pid), kAXExtrasMenuBarAttribute).flatMap { bar in
            session.elements(bar, kAXChildrenAttribute)
        }
    }

    private static func title(of element: AXRef, session: AXSession) -> String {
        for attribute in [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute] {
            if let value = session.string(element, attribute).value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return ""
    }
}

/// Whether the menu bar visibility assertion must be made again (M13, D11). It lives in
/// MenuBarAgent and has no invalidation callback (checked on 27.3: the class has only
/// `activate…` and `invalidate`), so a MenuBarAgent restart is noticed by its pid: when
/// the agent that took the assertion is gone and another one runs, ask again. While no
/// agent runs, wait for the new one; with no pid known from activation, there is nothing
/// to compare, and the caller records the current pid instead.
enum MenuBarAssertionCheck {
    static func needsRearm(armedAgentPID: pid_t?, currentAgentPID: pid_t?) -> Bool {
        guard let armedAgentPID, let currentAgentPID else { return false }
        return armedAgentPID != currentAgentPID
    }
}
