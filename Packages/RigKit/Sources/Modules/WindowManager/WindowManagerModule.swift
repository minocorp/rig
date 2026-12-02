import AppKit
import ApplicationServices
import SwiftUI
import CoreKit
import CoreUI
import PlatformCBridge
import os

public enum WindowSnapAction: String, CaseIterable, Sendable {
    case leftHalf = "windowManager.leftHalf"
    case rightHalf = "windowManager.rightHalf"
    case topHalf = "windowManager.topHalf"
    case bottomHalf = "windowManager.bottomHalf"
    case topLeftQuarter = "windowManager.topLeftQuarter"
    case topRightQuarter = "windowManager.topRightQuarter"
    case bottomLeftQuarter = "windowManager.bottomLeftQuarter"
    case bottomRightQuarter = "windowManager.bottomRightQuarter"
    case maximize = "windowManager.maximize"
    case center = "windowManager.center"
    case leftThird = "windowManager.leftThird"
    case centerThird = "windowManager.centerThird"
    case rightThird = "windowManager.rightThird"
    case leftTwoThirds = "windowManager.leftTwoThirds"
    case rightTwoThirds = "windowManager.rightTwoThirds"
    case restore = "windowManager.restore"
    case nextDisplay = "windowManager.nextDisplay"
    case previousDisplay = "windowManager.previousDisplay"

    public var title: String {
        switch self {
        case .leftHalf: return "Left Half"
        case .rightHalf: return "Right Half"
        case .topHalf: return "Top Half"
        case .bottomHalf: return "Bottom Half"
        case .topLeftQuarter: return "Top-Left Quarter"
        case .topRightQuarter: return "Top-Right Quarter"
        case .bottomLeftQuarter: return "Bottom-Left Quarter"
        case .bottomRightQuarter: return "Bottom-Right Quarter"
        case .maximize: return "Maximize"
        case .center: return "Center"
        case .leftThird: return "Left Third"
        case .centerThird: return "Center Third"
        case .rightThird: return "Right Third"
        case .leftTwoThirds: return "Left Two-Thirds"
        case .rightTwoThirds: return "Right Two-Thirds"
        case .restore: return "Restore"
        case .nextDisplay: return "Next Display"
        case .previousDisplay: return "Previous Display"
        }
    }
}

@MainActor
public final class WindowManagerModule: UtilityModule {
    public let id = RigModuleID.windowManager
    public let name = "Window Manager"
    public let summary = "Snap windows to halves, thirds, quarters, and other displays"
    public let requiredPermissions: Set<SystemPermission> = [.accessibility]

    private let axQueue = DispatchQueue(label: "ai.minocorp.rig.window-manager.ax", qos: .userInteractive)
    private let restoreFrames = OSAllocatedUnfairLock(initialState: [UInt32: CGRect]())
    private var mouseDownMonitor: Any?
    private var dragMonitor: Any?
    private var mouseUpMonitor: Any?
    private var previewWindow: NSPanel?
    private var pendingEdgeAction: WindowSnapAction?
    private var dragStartWindowOrigin: CGPoint?
    private var isDraggingWindow: Bool = false
    private var currentGap: CGFloat = 8
    private var snapOnDrag: Bool = true

    public init() {}

    public func start(context: ModuleContext) async throws {
        loadSettings(from: context.configStore)

        for action in WindowSnapAction.allCases {
            context.hotkeyRegistry.registerDescriptor(
                HotkeyDescriptor(
                    id: action.rawValue,
                    moduleID: id,
                    moduleName: name,
                    actionTitle: action.title,
                    usesCarbonEngine: true
                )
            )
            context.hotkeyRegistry.bindCarbonAction(id: action.rawValue) { [weak self] in
                self?.perform(action)
            }
        }

        if snapOnDrag {
            installDragMonitors()
        }
    }

    public func stop() async {
        removeDragMonitors()
        hideSnapPreview()
    }

    public func reloadConfig(context: ModuleContext) async {
        loadSettings(from: context.configStore)
        if snapOnDrag {
            installDragMonitors()
        } else {
            removeDragMonitors()
            hideSnapPreview()
        }
    }

    private func loadSettings(from store: ConfigStore) {
        currentGap = CGFloat(store.moduleValue(moduleID: id, key: "gap")?.doubleValue ?? 8)
        snapOnDrag = store.moduleValue(moduleID: id, key: "snapOnDrag")?.boolValue ?? true
    }

    public func perform(_ action: WindowSnapAction) {
        let gap = currentGap
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        guard let frontApp = NSWorkspace.shared.frontmostApplication else { return }

        // If the frontmost app is Rig itself, never call AXUIElement off the main thread
        // (HIServices short-circuits in-process and hits NSWindow._setFrameCommon on the caller thread).
        if frontApp.processIdentifier == getpid() {
            snapOwnWindow(action: action, gap: gap, screens: screens)
            return
        }

        let targetPID = frontApp.processIdentifier
        let primaryHeight = screens[0].frame.height
        let screenRects = screens.map { screen -> (visible: CGRect, full: CGRect) in
            let vf = screen.visibleFrame
            let axRect = CGRect(
                x: vf.origin.x,
                y: primaryHeight - (vf.origin.y + vf.height),
                width: vf.width,
                height: vf.height
            )
            let fullAX = CGRect(
                x: screen.frame.origin.x,
                y: primaryHeight - (screen.frame.origin.y + screen.frame.height),
                width: screen.frame.width,
                height: screen.frame.height
            )
            return (axRect, fullAX)
        }

        let framesStore = restoreFrames
        axQueue.async {
            Self.applySnap(pid: targetPID, action: action, gap: gap, screenRects: screenRects, restoreFrames: framesStore)
        }
    }

    private func snapOwnWindow(action: WindowSnapAction, gap: CGFloat, screens: [NSScreen]) {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        let primaryHeight = screens[0].frame.height
        let screenRects = screens.map { screen -> (visible: CGRect, full: CGRect) in
            let vf = screen.visibleFrame
            let axRect = CGRect(
                x: vf.origin.x,
                y: primaryHeight - (vf.origin.y + vf.height),
                width: vf.width,
                height: vf.height
            )
            let fullAX = CGRect(
                x: screen.frame.origin.x,
                y: primaryHeight - (screen.frame.origin.y + screen.frame.height),
                width: screen.frame.width,
                height: screen.frame.height
            )
            return (axRect, fullAX)
        }

        let curAppKit = window.frame
        let curAX = CGRect(
            x: curAppKit.origin.x,
            y: primaryHeight - (curAppKit.origin.y + curAppKit.height),
            width: curAppKit.width,
            height: curAppKit.height
        )
        let windowKey = UInt32(bitPattern: Int32(truncatingIfNeeded: window.windowNumber))

        if action == .restore {
            guard let originalAX = restoreFrames.withLock({ $0.removeValue(forKey: windowKey) }) else { return }
            let targetAppKit = NSRect(
                x: originalAX.origin.x,
                y: primaryHeight - (originalAX.origin.y + originalAX.height),
                width: originalAX.width,
                height: originalAX.height
            )
            window.setFrame(targetAppKit, display: true, animate: true)
            return
        }

        restoreFrames.withLock { store in
            if store[windowKey] == nil {
                store[windowKey] = curAX
            }
        }

        let currentIndex = Self.screenIndex(for: curAX, in: screenRects)
        let visible = screenRects[currentIndex].visible

        let targetAX: CGRect
        switch action {
        case .nextDisplay, .previousDisplay:
            guard screenRects.count > 1 else { return }
            let delta = action == .nextDisplay ? 1 : -1
            let nextIndex = (currentIndex + delta + screenRects.count) % screenRects.count
            let nextVisible = screenRects[nextIndex].visible
            let newW = min(curAX.width, nextVisible.width - gap * 2)
            let newH = min(curAX.height, nextVisible.height - gap * 2)
            targetAX = CGRect(x: nextVisible.midX - newW / 2, y: nextVisible.midY - newH / 2, width: newW, height: newH)
        default:
            targetAX = Self.computeTargetFrame(action: action, in: visible, gap: gap, currentSize: curAX.size)
        }

        let targetAppKit = NSRect(
            x: targetAX.origin.x,
            y: primaryHeight - (targetAX.origin.y + targetAX.height),
            width: targetAX.width,
            height: targetAX.height
        )
        window.setFrame(targetAppKit, display: true, animate: true)
    }

    private nonisolated static func applySnap(
        pid: pid_t,
        action: WindowSnapAction,
        gap: CGFloat,
        screenRects: [(visible: CGRect, full: CGRect)],
        restoreFrames: OSAllocatedUnfairLock<[UInt32: CGRect]>
    ) {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.3)

        var focusedWindowRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedWindowRef) == .success,
              let windowRef = focusedWindowRef else {
            return
        }
        let windowElement = unsafeDowncast(windowRef, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(windowElement, 0.3)

        guard let currentFrame = readWindowFrame(windowElement) else { return }

        var wid: CGWindowID = kCGNullWindowID
        let windowKey: UInt32 = RigAXGetWindowID(windowElement, &wid) ? wid : UInt32(bitPattern: pid)

        if action == .restore {
            guard let originalFrame = restoreFrames.withLock({ $0.removeValue(forKey: windowKey) }) else {
                return
            }
            writeWindowFrame(windowElement, frame: originalFrame)
            return
        }

        restoreFrames.withLock { store in
            if store[windowKey] == nil {
                store[windowKey] = currentFrame
            }
        }

        let currentIndex = screenIndex(for: currentFrame, in: screenRects)
        let visible = screenRects[currentIndex].visible

        let targetFrame: CGRect
        switch action {
        case .nextDisplay, .previousDisplay:
            guard screenRects.count > 1 else { return }
            let delta = action == .nextDisplay ? 1 : -1
            let nextIndex = (currentIndex + delta + screenRects.count) % screenRects.count
            let nextVisible = screenRects[nextIndex].visible
            let ratioX = visible.width > 0 ? (currentFrame.minX - visible.minX) / visible.width : 0
            let ratioY = visible.height > 0 ? (currentFrame.minY - visible.minY) / visible.height : 0
            let newW = min(currentFrame.width, nextVisible.width - gap * 2)
            let newH = min(currentFrame.height, nextVisible.height - gap * 2)
            targetFrame = CGRect(
                x: nextVisible.minX + max(gap, min(ratioX * nextVisible.width, nextVisible.width - newW - gap)),
                y: nextVisible.minY + max(gap, min(ratioY * nextVisible.height, nextVisible.height - newH - gap)),
                width: newW,
                height: newH
            )
        default:
            targetFrame = computeTargetFrame(action: action, in: visible, gap: gap, currentSize: currentFrame.size)
        }

        writeWindowFrame(windowElement, frame: targetFrame)
    }

    private nonisolated static func computeTargetFrame(
        action: WindowSnapAction,
        in visible: CGRect,
        gap: CGFloat,
        currentSize: CGSize
    ) -> CGRect {
        let usable = visible.insetBy(dx: gap, dy: gap)
        let halfW = (usable.width - gap) / 2
        let halfH = (usable.height - gap) / 2
        let thirdW = (usable.width - gap * 2) / 3

        switch action {
        case .leftHalf:
            return CGRect(x: usable.minX, y: usable.minY, width: halfW, height: usable.height)
        case .rightHalf:
            return CGRect(x: usable.minX + halfW + gap, y: usable.minY, width: halfW, height: usable.height)
        case .topHalf:
            return CGRect(x: usable.minX, y: usable.minY, width: usable.width, height: halfH)
        case .bottomHalf:
            return CGRect(x: usable.minX, y: usable.minY + halfH + gap, width: usable.width, height: halfH)
        case .topLeftQuarter:
            return CGRect(x: usable.minX, y: usable.minY, width: halfW, height: halfH)
        case .topRightQuarter:
            return CGRect(x: usable.minX + halfW + gap, y: usable.minY, width: halfW, height: halfH)
        case .bottomLeftQuarter:
            return CGRect(x: usable.minX, y: usable.minY + halfH + gap, width: halfW, height: halfH)
        case .bottomRightQuarter:
            return CGRect(x: usable.minX + halfW + gap, y: usable.minY + halfH + gap, width: halfW, height: halfH)
        case .maximize:
            return usable
        case .center:
            let w = min(currentSize.width, usable.width)
            let h = min(currentSize.height, usable.height)
            return CGRect(x: usable.midX - w / 2, y: usable.midY - h / 2, width: w, height: h)
        case .leftThird:
            return CGRect(x: usable.minX, y: usable.minY, width: thirdW, height: usable.height)
        case .centerThird:
            return CGRect(x: usable.minX + thirdW + gap, y: usable.minY, width: thirdW, height: usable.height)
        case .rightThird:
            return CGRect(x: usable.minX + (thirdW + gap) * 2, y: usable.minY, width: thirdW, height: usable.height)
        case .leftTwoThirds:
            return CGRect(x: usable.minX, y: usable.minY, width: thirdW * 2 + gap, height: usable.height)
        case .rightTwoThirds:
            return CGRect(x: usable.minX + thirdW + gap, y: usable.minY, width: thirdW * 2 + gap, height: usable.height)
        case .restore, .nextDisplay, .previousDisplay:
            return usable
        }
    }

    private nonisolated static func screenIndex(
        for frame: CGRect,
        in screens: [(visible: CGRect, full: CGRect)]
    ) -> Int {
        let center = CGPoint(x: frame.midX, y: frame.midY)
        if let idx = screens.firstIndex(where: { $0.full.contains(center) }) {
            return idx
        }
        return 0
    }

    private nonisolated static func readWindowFrame(_ window: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef, let sizeVal = sizeRef else {
            return nil
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(unsafeDowncast(posVal, to: AXValue.self), .cgPoint, &point)
        AXValueGetValue(unsafeDowncast(sizeVal, to: AXValue.self), .cgSize, &size)
        return CGRect(origin: point, size: size)
    }

    private nonisolated static func writeWindowFrame(_ window: AXUIElement, frame: CGRect) {
        var origin = frame.origin
        var size = frame.size
        if let posVal = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posVal)
        }
        if let sizeVal = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeVal)
        }
        // Second position pass ensures apps with minimum-size constraints align cleanly.
        if let posVal = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posVal)
        }
    }

    // MARK: - Passive Drag-to-Edge Snap

    private func installDragMonitors() {
        guard dragMonitor == nil else { return }
        mouseDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.captureDragStartWindow()
            }
        }
        dragMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleMouseDrag()
            }
        }
        mouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleMouseUp()
            }
        }
    }

    private func removeDragMonitors() {
        if let m = mouseDownMonitor { NSEvent.removeMonitor(m); mouseDownMonitor = nil }
        if let m = dragMonitor { NSEvent.removeMonitor(m); dragMonitor = nil }
        if let m = mouseUpMonitor { NSEvent.removeMonitor(m); mouseUpMonitor = nil }
        pendingEdgeAction = nil
        dragStartWindowOrigin = nil
        isDraggingWindow = false
    }

    private func captureDragStartWindow() {
        dragStartWindowOrigin = nil
        isDraggingWindow = false
        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              frontApp.processIdentifier != getpid() else {
            return
        }
        let pid = frontApp.processIdentifier
        axQueue.async { [weak self] in
            let appEl = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appEl, 0.15)
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &ref) == .success,
                  let winRef = ref,
                  let frame = Self.readWindowFrame(unsafeDowncast(winRef, to: AXUIElement.self)) else {
                return
            }
            let origin = frame.origin
            Task { @MainActor [weak self] in
                self?.dragStartWindowOrigin = origin
            }
        }
    }

    private func handleMouseDrag() {
        let loc = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(loc) }) else {
            hideSnapPreview()
            return
        }

        if !isDraggingWindow, let startOrigin = dragStartWindowOrigin,
           let frontApp = NSWorkspace.shared.frontmostApplication,
           frontApp.processIdentifier != getpid() {
            let pid = frontApp.processIdentifier
            axQueue.async { [weak self] in
                let appEl = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(appEl, 0.1)
                var ref: CFTypeRef?
                guard AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &ref) == .success,
                      let winRef = ref,
                      let frame = Self.readWindowFrame(unsafeDowncast(winRef, to: AXUIElement.self)) else {
                    return
                }
                if hypot(frame.origin.x - startOrigin.x, frame.origin.y - startOrigin.y) > 4 {
                    Task { @MainActor [weak self] in
                        self?.isDraggingWindow = true
                    }
                }
            }
        }

        guard isDraggingWindow else {
            pendingEdgeAction = nil
            hideSnapPreview()
            return
        }

        let threshold: CGFloat = 10
        let cornerZone: CGFloat = 60
        let frame = screen.visibleFrame
        let action: WindowSnapAction?
        if loc.x <= frame.minX + threshold && loc.y >= frame.maxY - cornerZone {
            action = .topLeftQuarter
        } else if loc.x >= frame.maxX - threshold && loc.y >= frame.maxY - cornerZone {
            action = .topRightQuarter
        } else if loc.x <= frame.minX + threshold && loc.y <= frame.minY + cornerZone {
            action = .bottomLeftQuarter
        } else if loc.x >= frame.maxX - threshold && loc.y <= frame.minY + cornerZone {
            action = .bottomRightQuarter
        } else if loc.x <= frame.minX + threshold {
            action = .leftHalf
        } else if loc.x >= frame.maxX - threshold {
            action = .rightHalf
        } else if loc.y >= frame.maxY - threshold {
            action = .maximize
        } else {
            action = nil
        }

        if let action {
            pendingEdgeAction = action
            showSnapPreview(action: action, on: screen)
        } else {
            pendingEdgeAction = nil
            hideSnapPreview()
        }
    }

    private func handleMouseUp() {
        let shouldSnap = isDraggingWindow
        isDraggingWindow = false
        dragStartWindowOrigin = nil
        if shouldSnap, let action = pendingEdgeAction {
            pendingEdgeAction = nil
            hideSnapPreview()
            perform(action)
        } else {
            pendingEdgeAction = nil
            hideSnapPreview()
        }
    }

    private func showSnapPreview(action: WindowSnapAction, on screen: NSScreen) {
        let gap = currentGap
        let usable = screen.visibleFrame.insetBy(dx: gap, dy: gap)
        let halfW = (usable.width - gap) / 2
        let halfH = (usable.height - gap) / 2
        let previewRect: NSRect
        switch action {
        case .leftHalf:
            previewRect = NSRect(x: usable.minX, y: usable.minY, width: halfW, height: usable.height)
        case .rightHalf:
            previewRect = NSRect(x: usable.minX + halfW + gap, y: usable.minY, width: halfW, height: usable.height)
        case .topLeftQuarter:
            previewRect = NSRect(x: usable.minX, y: usable.minY + halfH + gap, width: halfW, height: halfH)
        case .topRightQuarter:
            previewRect = NSRect(x: usable.minX + halfW + gap, y: usable.minY + halfH + gap, width: halfW, height: halfH)
        case .bottomLeftQuarter:
            previewRect = NSRect(x: usable.minX, y: usable.minY, width: halfW, height: halfH)
        case .bottomRightQuarter:
            previewRect = NSRect(x: usable.minX + halfW + gap, y: usable.minY, width: halfW, height: halfH)
        default:
            previewRect = usable
        }

        let panel = previewWindow ?? {
            let p = NSPanel(
                contentRect: previewRect,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.level = .floating
            p.isOpaque = false
            p.backgroundColor = .clear
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .transient]
            let box = NSView(frame: NSRect(origin: .zero, size: previewRect.size))
            box.wantsLayer = true
            box.layer?.cornerRadius = 12
            box.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
            box.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.65).cgColor
            box.layer?.borderWidth = 1.5
            p.contentView = box
            self.previewWindow = p
            return p
        }()

        panel.setFrame(previewRect, display: true)
        panel.orderFrontRegardless()
    }

    private func hideSnapPreview() {
        previewWindow?.orderOut(nil)
    }

    public func makeSettingsView(context: ModuleContext) -> AnyView {
        AnyView(WindowManagerSettingsView(module: self, configStore: context.configStore))
    }
}

private struct WindowManagerSettingsView: View {
    let module: WindowManagerModule
    let configStore: ConfigStore

    private var gap: Double {
        configStore.moduleValue(moduleID: RigModuleID.windowManager, key: "gap")?.doubleValue ?? 8
    }

    private var snapOnDrag: Bool {
        configStore.moduleValue(moduleID: RigModuleID.windowManager, key: "snapOnDrag")?.boolValue ?? true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupedSection {
                SettingsRow("Snap when dragging to screen edges") {
                    Toggle("", isOn: Binding(
                        get: { snapOnDrag },
                        set: { configStore.setModuleValue(moduleID: RigModuleID.windowManager, key: "snapOnDrag", value: .bool($0)) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                InsetDivider()
                SettingsRow("Window gap") {
                    HStack(spacing: 10) {
                        Slider(
                            value: Binding(
                                get: { gap },
                                set: { configStore.setModuleValue(moduleID: RigModuleID.windowManager, key: "gap", value: .number($0.rounded())) }
                            ),
                            in: 0...24,
                            step: 2
                        )
                        .frame(width: 120)
                        Text("\(Int(gap)) px")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 38, alignment: .trailing)
                    }
                }
            }

            GroupedSection("Layouts") {
                ForEach(Array(WindowSnapAction.allCases.enumerated()), id: \.element.rawValue) { idx, action in
                    if idx > 0 { InsetDivider() }
                    SettingsRow(action.title) {
                        Text(configStore.hotkey(for: action.rawValue)?.displayString ?? "Unassigned")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
