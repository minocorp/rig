import AppKit
import ApplicationServices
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

/// Reads and presses status items through the apps that own them.
///
/// CGWindowList can no longer say which app owns an item: on macOS 26 every status-item
/// window belongs to Control Center, and on macOS 27 there are no status-item windows,
/// because MenuBarAgent draws the whole bar. Each app's `AXExtrasMenuBar` still lists its
/// own items with their frames on both.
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

    @MainActor
    static func runningApps(excluding ownPID: pid_t) -> [RunningApp] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            let pid = app.processIdentifier
            guard pid > 0, pid != ownPID, !app.isTerminated else { return nil }
            return RunningApp(
                pid: pid,
                name: app.localizedName ?? app.bundleIdentifier ?? "Unknown",
                bundleIdentifier: app.bundleIdentifier
            )
        }
    }

    /// Every app's status items. Each request times out quickly so one hung app can't
    /// stall the scan. Call it off the main thread.
    static func scan(_ apps: [RunningApp]) -> [MenuBarExtraItem] {
        var items: [MenuBarExtraItem] = []
        for app in apps {
            for (index, element) in extrasChildren(pid: app.pid, timeout: 0.25).enumerated() {
                if let item = makeItem(element, app: app, path: [index]) {
                    items.append(item)
                } else if string(element, kAXRoleAttribute) == kAXGroupRole {
                    // On macOS 27 MenuBarAgent wraps each of its own items in a group.
                    for (childIndex, child) in children(of: element, timeout: 0.25).enumerated() {
                        if let item = makeItem(child, app: app, path: [index, childIndex]) {
                            items.append(item)
                        }
                    }
                }
            }
        }
        return items
    }

    private static func makeItem(_ element: AXUIElement, app: RunningApp, path: [Int]) -> MenuBarExtraItem? {
        guard string(element, kAXRoleAttribute) == kAXMenuBarItemRole,
              let frame = frame(of: element),
              frame.width > 0, frame.height > 0 else { return nil }
        let title = title(of: element)
        let isAgent = app.bundleIdentifier == menuBarAgentBundleIdentifier
        return MenuBarExtraItem(
            ownerPID: app.pid,
            // "MenuBarAgent" means nothing to people; its items are named "Clock" and so on.
            ownerName: isAgent && !title.isEmpty ? title : app.name,
            bundleIdentifier: app.bundleIdentifier,
            title: title,
            identifier: string(element, kAXIdentifierAttribute),
            path: path,
            frame: frame
        )
    }

    /// Presses one item. Opening a menu keeps the owning app busy until the menu closes,
    /// so the request reports `kAXErrorCannotComplete` although the menu opened (seen on
    /// macOS 26.6 and 27.2); that counts as pressed.
    static func press(_ item: MenuBarExtraItem) -> PressOutcome {
        guard let element = resolve(item) else { return .notFound }
        let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
        switch result {
        case .success, .cannotComplete:
            return .pressed
        default:
            return .failed(result.rawValue)
        }
    }

    static func currentFrame(of item: MenuBarExtraItem) -> CGRect? {
        resolve(item).flatMap(frame(of:))
    }

    private static func resolve(_ item: MenuBarExtraItem) -> AXUIElement? {
        let top = extrasChildren(pid: item.ownerPID, timeout: 1.0)
        var found: AXUIElement?
        var level = top
        for (depth, index) in item.path.enumerated() {
            guard index < level.count else { found = nil; break }
            found = level[index]
            if depth < item.path.count - 1 {
                level = children(of: level[index], timeout: 1.0)
            }
        }
        if let found, title(of: found) == item.title {
            return found
        }
        // The app rebuilt its items since the scan; find the same title instead.
        if !item.title.isEmpty {
            for element in top {
                if title(of: element) == item.title { return element }
                if let match = children(of: element, timeout: 1.0).first(where: { title(of: $0) == item.title }) {
                    return match
                }
            }
        }
        return found
    }

    private static func children(of element: AXUIElement, timeout: Float) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
              let children = value as? [AXUIElement] else {
            return []
        }
        for child in children {
            AXUIElementSetMessagingTimeout(child, timeout)
        }
        return children
    }

    private static func extrasChildren(pid: pid_t, timeout: Float) -> [AXUIElement] {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, timeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXExtrasMenuBarAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return []
        }
        let bar = value as! AXUIElement
        AXUIElementSetMessagingTimeout(bar, timeout)
        var childrenValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(bar, kAXChildrenAttribute as CFString, &childrenValue) == .success,
              let children = childrenValue as? [AXUIElement] else {
            return []
        }
        for child in children {
            AXUIElementSetMessagingTimeout(child, timeout)
        }
        return children
    }

    private static func title(of element: AXUIElement) -> String {
        for attribute in [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute] {
            if let value = string(element, attribute)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return ""
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let positionValue, let sizeValue,
              CFGetTypeID(positionValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID() else {
            return nil
        }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &origin),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }
}
