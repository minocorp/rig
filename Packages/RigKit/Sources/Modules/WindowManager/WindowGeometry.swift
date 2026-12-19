import CoreGraphics
import CoreKit
import Foundation

/// A screen in AX coordinates (top-left origin of the primary screen).
struct ScreenRect: Sendable, Equatable {
    let visible: CGRect
    let full: CGRect
}

/// Frame math for snapping, edge zones and layouts. Pure, so it can be tested.
enum WindowGeometry {
    static func appKitToAX(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.origin.x, y: primaryHeight - (rect.origin.y + rect.height), width: rect.width, height: rect.height)
    }

    static func axToAppKit(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.origin.x, y: primaryHeight - (rect.origin.y + rect.height), width: rect.width, height: rect.height)
    }

    /// Screens in AX coordinates. The first screen is the primary one.
    static func screenRects(_ screens: [(frame: CGRect, visibleFrame: CGRect)]) -> [ScreenRect] {
        guard let primary = screens.first else { return [] }
        let primaryHeight = primary.frame.height
        return screens.map { screen in
            ScreenRect(
                visible: appKitToAX(screen.visibleFrame, primaryHeight: primaryHeight),
                full: appKitToAX(screen.frame, primaryHeight: primaryHeight)
            )
        }
    }

    /// The screen holding the frame's center, else the one it overlaps most, else 0.
    static func screenIndex(for frame: CGRect, in screens: [ScreenRect]) -> Int {
        let center = CGPoint(x: frame.midX, y: frame.midY)
        if let index = screens.firstIndex(where: { $0.full.contains(center) }) {
            return index
        }
        var bestIndex = 0
        var bestArea: CGFloat = -1
        for (index, screen) in screens.enumerated() {
            let intersection = frame.intersection(screen.full)
            let area = intersection.isNull ? 0 : intersection.width * intersection.height
            if area > bestArea {
                bestArea = area
                bestIndex = index
            }
        }
        return bestIndex
    }

    /// The gap from settings in points, clamped to the slider's range (W6).
    static func gap(_ configured: Double) -> CGFloat {
        CGFloat(configured.clamped(to: WindowManagerConfig.gapRange, nanDefault: WindowManagerConfig.defaultGap))
    }

    static func approximatelyEqual(_ a: CGRect, _ b: CGRect, tolerance: CGFloat) -> Bool {
        abs(a.origin.x - b.origin.x) <= tolerance
            && abs(a.origin.y - b.origin.y) <= tolerance
            && abs(a.size.width - b.size.width) <= tolerance
            && abs(a.size.height - b.size.height) <= tolerance
    }

    static func displayMoveFrame(currentFrame: CGRect, from visible: CGRect, to nextVisible: CGRect, gap: CGFloat) -> CGRect {
        let ratioX = visible.width > 0 ? (currentFrame.minX - visible.minX) / visible.width : 0
        let ratioY = visible.height > 0 ? (currentFrame.minY - visible.minY) / visible.height : 0
        let newW = min(currentFrame.width, max(120, nextVisible.width - gap * 2))
        let newH = min(currentFrame.height, max(120, nextVisible.height - gap * 2))
        let maxX = max(gap, nextVisible.width - newW - gap)
        let maxY = max(gap, nextVisible.height - newH - gap)
        return CGRect(
            x: nextVisible.minX + max(gap, min(ratioX * nextVisible.width, maxX)),
            y: nextVisible.minY + max(gap, min(ratioY * nextVisible.height, maxY)),
            width: newW,
            height: newH
        )
    }

    static func targetFrame(action: WindowSnapAction, in visible: CGRect, gap: CGFloat, currentSize: CGSize) -> CGRect {
        let usable = visible.insetBy(dx: gap, dy: gap)
        let halfW = floor((usable.width - gap) / 2)
        let halfH = floor((usable.height - gap) / 2)
        let thirdW = floor((usable.width - gap * 2) / 3)

        switch action {
        case .leftHalf:
            return CGRect(x: usable.minX, y: usable.minY, width: halfW, height: usable.height)
        case .rightHalf:
            return CGRect(x: usable.minX + halfW + gap, y: usable.minY, width: usable.width - halfW - gap, height: usable.height)
        case .topHalf:
            return CGRect(x: usable.minX, y: usable.minY, width: usable.width, height: halfH)
        case .bottomHalf:
            return CGRect(x: usable.minX, y: usable.minY + halfH + gap, width: usable.width, height: usable.height - halfH - gap)
        case .topLeftQuarter:
            return CGRect(x: usable.minX, y: usable.minY, width: halfW, height: halfH)
        case .topRightQuarter:
            return CGRect(x: usable.minX + halfW + gap, y: usable.minY, width: usable.width - halfW - gap, height: halfH)
        case .bottomLeftQuarter:
            return CGRect(x: usable.minX, y: usable.minY + halfH + gap, width: halfW, height: usable.height - halfH - gap)
        case .bottomRightQuarter:
            return CGRect(x: usable.minX + halfW + gap, y: usable.minY + halfH + gap, width: usable.width - halfW - gap, height: usable.height - halfH - gap)
        case .leftThird:
            return CGRect(x: usable.minX, y: usable.minY, width: thirdW, height: usable.height)
        case .centerThird:
            return CGRect(x: usable.minX + thirdW + gap, y: usable.minY, width: thirdW, height: usable.height)
        case .rightThird:
            let x = usable.minX + (thirdW + gap) * 2
            return CGRect(x: x, y: usable.minY, width: usable.maxX - x, height: usable.height)
        case .leftTwoThirds:
            return CGRect(x: usable.minX, y: usable.minY, width: thirdW * 2 + gap, height: usable.height)
        case .rightTwoThirds:
            let x = usable.minX + thirdW + gap
            return CGRect(x: x, y: usable.minY, width: usable.maxX - x, height: usable.height)
        case .topLeftSixth:
            return CGRect(x: usable.minX, y: usable.minY, width: thirdW, height: halfH)
        case .topCenterSixth:
            return CGRect(x: usable.minX + thirdW + gap, y: usable.minY, width: thirdW, height: halfH)
        case .topRightSixth:
            let x = usable.minX + (thirdW + gap) * 2
            return CGRect(x: x, y: usable.minY, width: usable.maxX - x, height: halfH)
        case .bottomLeftSixth:
            return CGRect(x: usable.minX, y: usable.minY + halfH + gap, width: thirdW, height: usable.height - halfH - gap)
        case .bottomCenterSixth:
            return CGRect(x: usable.minX + thirdW + gap, y: usable.minY + halfH + gap, width: thirdW, height: usable.height - halfH - gap)
        case .bottomRightSixth:
            let x = usable.minX + (thirdW + gap) * 2
            return CGRect(x: x, y: usable.minY + halfH + gap, width: usable.maxX - x, height: usable.height - halfH - gap)
        case .maximize:
            return usable
        case .almostMaximize:
            let w = floor(usable.width * 0.9)
            let h = floor(usable.height * 0.9)
            return CGRect(x: floor(usable.midX - w / 2), y: floor(usable.midY - h / 2), width: w, height: h)
        case .center:
            let w = min(currentSize.width, usable.width)
            let h = min(currentSize.height, usable.height)
            return CGRect(x: floor(usable.midX - w / 2), y: floor(usable.midY - h / 2), width: w, height: h)
        case .restore, .nextDisplay, .previousDisplay:
            return usable
        }
    }

    /// The origin and size to write through AX: rounded, at least 100 x 80, and nil for a
    /// frame that is not finite.
    static func writable(_ frame: CGRect) -> (origin: CGPoint, size: CGSize)? {
        guard frame.origin.x.isFinite, frame.origin.y.isFinite,
              frame.size.width.isFinite, frame.size.height.isFinite else {
            return nil
        }
        return (
            CGPoint(x: frame.origin.x.rounded(), y: frame.origin.y.rounded()),
            CGSize(width: max(100, frame.size.width.rounded()), height: max(80, frame.size.height.rounded()))
        )
    }

    // MARK: Dragging

    /// Where a mouse-down landed relative to the focused window (AX coordinates).
    static func grabZone(mouse: CGPoint, frame: CGRect) -> (inWindowColumns: Bool, inTitleBar: Bool) {
        let inColumns = mouse.x >= frame.minX && mouse.x <= frame.maxX
        let band = min(72, max(44, frame.height * 0.14))
        let inTitleBar = inColumns && mouse.y >= frame.minY - 2 && mouse.y <= frame.minY + band
        return (inColumns, inTitleBar)
    }

    /// Roles under the pointer where a drag selects text or scrolls rather than moving the window.
    static let nonDraggableRoles: Set<String> = [
        "AXTextArea",
        "AXTextField",
        "AXStaticText",
        "AXScrollArea",
        "AXWebArea"
    ]

    /// The window moved but kept its size, so the user is dragging it.
    static func isWindowDrag(start: CGRect, current: CGRect) -> Bool {
        let moved = hypot(current.origin.x - start.origin.x, current.origin.y - start.origin.y)
        return moved > 6 && abs(current.width - start.width) < 2 && abs(current.height - start.height) < 2
    }

    /// The snap zone under the cursor while dragging (AppKit coordinates).
    static func edgeSnapZone(cursor loc: CGPoint, visibleFrame frame: CGRect) -> WindowSnapAction? {
        let edgeThreshold: CGFloat = 14
        let cornerZone: CGFloat = 76

        let nearLeft = loc.x <= frame.minX + edgeThreshold
        let nearRight = loc.x >= frame.maxX - edgeThreshold
        let nearTop = loc.y >= frame.maxY - edgeThreshold
        let nearBottom = loc.y <= frame.minY + edgeThreshold

        if (nearLeft && loc.y >= frame.maxY - cornerZone) || (nearTop && loc.x <= frame.minX + cornerZone) {
            return .topLeftQuarter
        }
        if (nearRight && loc.y >= frame.maxY - cornerZone) || (nearTop && loc.x >= frame.maxX - cornerZone) {
            return .topRightQuarter
        }
        if (nearLeft && loc.y <= frame.minY + cornerZone) || (nearBottom && loc.x <= frame.minX + cornerZone) {
            return .bottomLeftQuarter
        }
        if (nearRight && loc.y <= frame.minY + cornerZone) || (nearBottom && loc.x >= frame.maxX - cornerZone) {
            return .bottomRightQuarter
        }
        if nearLeft { return .leftHalf }
        if nearRight { return .rightHalf }
        if nearTop { return .maximize }
        if nearBottom {
            let relX = (loc.x - frame.minX) / max(1, frame.width)
            if relX < 1.0 / 3.0 {
                return .leftThird
            } else if relX <= 2.0 / 3.0 {
                return .centerThird
            } else {
                return .rightThird
            }
        }
        return nil
    }

    // MARK: Layouts

    /// A saved window position relative to its screen's visible area, or nil when the
    /// screen has no area.
    static func layoutSpec(
        frame: CGRect,
        screens: [ScreenRect],
        bundleID: String,
        appName: String
    ) -> WorkspaceWindowSpec? {
        guard !screens.isEmpty else { return nil }
        let index = screenIndex(for: frame, in: screens)
        let visible = screens[index].visible
        guard visible.width > 0, visible.height > 0 else { return nil }
        return WorkspaceWindowSpec(
            bundleID: bundleID,
            appName: appName,
            screenIndex: index,
            xRatio: Double((frame.minX - visible.minX) / visible.width),
            yRatio: Double((frame.minY - visible.minY) / visible.height),
            widthRatio: Double(frame.width / visible.width),
            heightRatio: Double(frame.height / visible.height)
        )
    }

    /// Where a saved window goes on the current screens. A screen that is gone falls back
    /// to the nearest index.
    static func layoutFrame(_ spec: WorkspaceWindowSpec, screens: [ScreenRect]) -> CGRect? {
        guard !screens.isEmpty else { return nil }
        let index = spec.screenIndex.clamped(to: 0...(screens.count - 1))
        let visible = screens[index].visible
        return CGRect(
            x: visible.minX + CGFloat(spec.xRatio) * visible.width,
            y: visible.minY + CGFloat(spec.yRatio) * visible.height,
            width: max(120, CGFloat(spec.widthRatio) * visible.width),
            height: max(100, CGFloat(spec.heightRatio) * visible.height)
        )
    }

    /// The process to restore each bundle's windows into: the lowest pid among its running
    /// instances, which is the one launched first.
    static func pidByBundle(_ apps: [(bundleID: String?, pid: pid_t)]) -> [String: pid_t] {
        var result: [String: pid_t] = [:]
        for app in apps where app.pid > 0 {
            guard let bundleID = app.bundleID else { continue }
            if let existing = result[bundleID], existing <= app.pid { continue }
            result[bundleID] = app.pid
        }
        return result
    }

    /// Saved windows grouped by the running process they belong to, in the order the
    /// bundles first appear in the preset. Bundles that are not running are skipped.
    static func restoreGroups(
        _ specs: [WorkspaceWindowSpec],
        pidByBundle: [String: pid_t]
    ) -> [(pid: pid_t, specs: [WorkspaceWindowSpec])] {
        var order: [String] = []
        var grouped: [String: [WorkspaceWindowSpec]] = [:]
        for spec in specs {
            if grouped[spec.bundleID] == nil {
                order.append(spec.bundleID)
            }
            grouped[spec.bundleID, default: []].append(spec)
        }
        return order.compactMap { bundleID in
            guard let pid = pidByBundle[bundleID], let specs = grouped[bundleID] else { return nil }
            return (pid, specs)
        }
    }
}
