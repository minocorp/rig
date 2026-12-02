import AppKit
@preconcurrency import ApplicationServices
@preconcurrency import Carbon
import Observation
import SwiftUI
import CoreKit
import CoreUI
import PlatformCBridge
import os

public enum WindowSnapAction: String, CaseIterable, Sendable, Identifiable {
    case leftHalf = "windowManager.leftHalf"
    case rightHalf = "windowManager.rightHalf"
    case topHalf = "windowManager.topHalf"
    case bottomHalf = "windowManager.bottomHalf"
    case topLeftQuarter = "windowManager.topLeftQuarter"
    case topRightQuarter = "windowManager.topRightQuarter"
    case bottomLeftQuarter = "windowManager.bottomLeftQuarter"
    case bottomRightQuarter = "windowManager.bottomRightQuarter"
    case leftThird = "windowManager.leftThird"
    case centerThird = "windowManager.centerThird"
    case rightThird = "windowManager.rightThird"
    case leftTwoThirds = "windowManager.leftTwoThirds"
    case rightTwoThirds = "windowManager.rightTwoThirds"
    case topLeftSixth = "windowManager.topLeftSixth"
    case topCenterSixth = "windowManager.topCenterSixth"
    case topRightSixth = "windowManager.topRightSixth"
    case bottomLeftSixth = "windowManager.bottomLeftSixth"
    case bottomCenterSixth = "windowManager.bottomCenterSixth"
    case bottomRightSixth = "windowManager.bottomRightSixth"
    case maximize = "windowManager.maximize"
    case almostMaximize = "windowManager.almostMaximize"
    case center = "windowManager.center"
    case restore = "windowManager.restore"
    case nextDisplay = "windowManager.nextDisplay"
    case previousDisplay = "windowManager.previousDisplay"

    public var id: String { rawValue }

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
        case .leftThird: return "Left Third"
        case .centerThird: return "Center Third"
        case .rightThird: return "Right Third"
        case .leftTwoThirds: return "Left Two-Thirds"
        case .rightTwoThirds: return "Right Two-Thirds"
        case .topLeftSixth: return "Top-Left Sixth"
        case .topCenterSixth: return "Top-Center Sixth"
        case .topRightSixth: return "Top-Right Sixth"
        case .bottomLeftSixth: return "Bottom-Left Sixth"
        case .bottomCenterSixth: return "Bottom-Center Sixth"
        case .bottomRightSixth: return "Bottom-Right Sixth"
        case .maximize: return "Maximize"
        case .almostMaximize: return "Almost Maximize"
        case .center: return "Center"
        case .restore: return "Restore"
        case .nextDisplay: return "Next Display"
        case .previousDisplay: return "Previous Display"
        }
    }

    public var defaultHotkey: HotkeySpec {
        let ctrlOpt = ["control", "option"]
        let ctrlOptShift = ["control", "option", "shift"]
        let ctrlOptCmd = ["control", "option", "command"]
        switch self {
        case .leftHalf: return HotkeySpec(keyCode: UInt32(kVK_LeftArrow), modifiers: ctrlOpt)
        case .rightHalf: return HotkeySpec(keyCode: UInt32(kVK_RightArrow), modifiers: ctrlOpt)
        case .topHalf: return HotkeySpec(keyCode: UInt32(kVK_UpArrow), modifiers: ctrlOpt)
        case .bottomHalf: return HotkeySpec(keyCode: UInt32(kVK_DownArrow), modifiers: ctrlOpt)
        case .topLeftQuarter: return HotkeySpec(keyCode: UInt32(kVK_ANSI_U), modifiers: ctrlOpt)
        case .topRightQuarter: return HotkeySpec(keyCode: UInt32(kVK_ANSI_I), modifiers: ctrlOpt)
        case .bottomLeftQuarter: return HotkeySpec(keyCode: UInt32(kVK_ANSI_J), modifiers: ctrlOpt)
        case .bottomRightQuarter: return HotkeySpec(keyCode: UInt32(kVK_ANSI_K), modifiers: ctrlOpt)
        case .leftThird: return HotkeySpec(keyCode: UInt32(kVK_ANSI_D), modifiers: ctrlOpt)
        case .centerThird: return HotkeySpec(keyCode: UInt32(kVK_ANSI_F), modifiers: ctrlOpt)
        case .rightThird: return HotkeySpec(keyCode: UInt32(kVK_ANSI_G), modifiers: ctrlOpt)
        case .leftTwoThirds: return HotkeySpec(keyCode: UInt32(kVK_ANSI_E), modifiers: ctrlOpt)
        case .rightTwoThirds: return HotkeySpec(keyCode: UInt32(kVK_ANSI_T), modifiers: ctrlOpt)
        case .topLeftSixth: return HotkeySpec(keyCode: UInt32(kVK_ANSI_U), modifiers: ctrlOptShift)
        case .topCenterSixth: return HotkeySpec(keyCode: UInt32(kVK_ANSI_I), modifiers: ctrlOptShift)
        case .topRightSixth: return HotkeySpec(keyCode: UInt32(kVK_ANSI_O), modifiers: ctrlOptShift)
        case .bottomLeftSixth: return HotkeySpec(keyCode: UInt32(kVK_ANSI_J), modifiers: ctrlOptShift)
        case .bottomCenterSixth: return HotkeySpec(keyCode: UInt32(kVK_ANSI_K), modifiers: ctrlOptShift)
        case .bottomRightSixth: return HotkeySpec(keyCode: UInt32(kVK_ANSI_L), modifiers: ctrlOptShift)
        case .maximize: return HotkeySpec(keyCode: UInt32(kVK_Return), modifiers: ctrlOpt)
        case .almostMaximize: return HotkeySpec(keyCode: UInt32(kVK_ANSI_M), modifiers: ctrlOpt)
        case .center: return HotkeySpec(keyCode: UInt32(kVK_ANSI_C), modifiers: ctrlOpt)
        case .restore: return HotkeySpec(keyCode: UInt32(kVK_Delete), modifiers: ctrlOpt)
        case .nextDisplay: return HotkeySpec(keyCode: UInt32(kVK_RightArrow), modifiers: ctrlOptCmd)
        case .previousDisplay: return HotkeySpec(keyCode: UInt32(kVK_LeftArrow), modifiers: ctrlOptCmd)
        }
    }

    var cycleSequence: [WindowSnapAction]? {
        switch self {
        case .leftHalf: return [.leftHalf, .leftTwoThirds, .leftThird]
        case .rightHalf: return [.rightHalf, .rightTwoThirds, .rightThird]
        default: return nil
        }
    }
}

public struct WorkspaceWindowSpec: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var bundleID: String
    public var appName: String
    public var screenIndex: Int
    public var xRatio: Double
    public var yRatio: Double
    public var widthRatio: Double
    public var heightRatio: Double

    public init(
        id: String = UUID().uuidString,
        bundleID: String,
        appName: String,
        screenIndex: Int,
        xRatio: Double,
        yRatio: Double,
        widthRatio: Double,
        heightRatio: Double
    ) {
        self.id = id
        self.bundleID = bundleID
        self.appName = appName
        self.screenIndex = screenIndex
        self.xRatio = xRatio
        self.yRatio = yRatio
        self.widthRatio = widthRatio
        self.heightRatio = heightRatio
    }
}

public struct WorkspaceLayoutPreset: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var createdAt: Date
    public var windows: [WorkspaceWindowSpec]

    public init(
        id: String = UUID().uuidString,
        name: String,
        createdAt: Date = Date(),
        windows: [WorkspaceWindowSpec]
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.windows = windows
    }
}

private struct WindowManagerConfig: Codable, Equatable, Sendable {
    var gap: Double
    var snapOnDrag: Bool
    var repeatedHotkeyCycling: Bool
    var excludedBundleIDs: [String]
    var savedLayouts: [WorkspaceLayoutPreset]

    static let defaultValue = WindowManagerConfig(
        gap: 8,
        snapOnDrag: true,
        repeatedHotkeyCycling: true,
        excludedBundleIDs: [],
        savedLayouts: []
    )

    init(
        gap: Double = 8,
        snapOnDrag: Bool = true,
        repeatedHotkeyCycling: Bool = true,
        excludedBundleIDs: [String] = [],
        savedLayouts: [WorkspaceLayoutPreset] = []
    ) {
        self.gap = gap
        self.snapOnDrag = snapOnDrag
        self.repeatedHotkeyCycling = repeatedHotkeyCycling
        self.excludedBundleIDs = excludedBundleIDs
        self.savedLayouts = savedLayouts
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.gap = try c.decodeIfPresent(Double.self, forKey: .gap) ?? 8
        self.snapOnDrag = try c.decodeIfPresent(Bool.self, forKey: .snapOnDrag) ?? true
        self.repeatedHotkeyCycling = try c.decodeIfPresent(Bool.self, forKey: .repeatedHotkeyCycling) ?? true
        self.excludedBundleIDs = try c.decodeIfPresent([String].self, forKey: .excludedBundleIDs) ?? []
        self.savedLayouts = try c.decodeIfPresent([WorkspaceLayoutPreset].self, forKey: .savedLayouts) ?? []
    }
}

private struct RestoreFrameEntry: Sendable {
    let pid: pid_t
    let frame: CGRect
}

private struct CycleTrackEntry: Sendable {
    let baseAction: WindowSnapAction
    let stepIndex: Int
    let appliedFrame: CGRect
    let timestamp: CFAbsoluteTime
}

private struct DragCaptureSnapshot: Sendable {
    let pid: pid_t
    let windowID: UInt32
    let startFrame: CGRect
    let titlebarHit: Bool
}

@MainActor
@Observable
public final class WindowManagerModule: UtilityModule {
    public let id = RigModuleID.windowManager
    public let name = "Window Manager"
    public let summary = "Snap windows to halves, thirds, quarters, sixths, and saved workspace layouts"
    public let category: ModuleCategory = .windows
    public let symbolName = "macwindow.on.rectangle"
    public let keywords = ["snap", "tile", "rectangle", "halves", "thirds", "quarters", "sixths", "layout", "workspace", "display"]
    public let requiredPermissions: Set<SystemPermission> = [.accessibility]

    private static let layoutHotkeyIDs = [
        "windowManager.layout1",
        "windowManager.layout2",
        "windowManager.layout3"
    ]

    public var defaultHotkeys: [String: HotkeySpec] {
        var map: [String: HotkeySpec] = [:]
        for action in WindowSnapAction.allCases {
            map[action.rawValue] = action.defaultHotkey
        }
        map[Self.layoutHotkeyIDs[0]] = HotkeySpec(keyCode: UInt32(kVK_ANSI_1), modifiers: ["control", "option", "shift"])
        map[Self.layoutHotkeyIDs[1]] = HotkeySpec(keyCode: UInt32(kVK_ANSI_2), modifiers: ["control", "option", "shift"])
        map[Self.layoutHotkeyIDs[2]] = HotkeySpec(keyCode: UInt32(kVK_ANSI_3), modifiers: ["control", "option", "shift"])
        return map
    }

    public var hotkeyDescriptors: [HotkeyDescriptor] {
        var list = WindowSnapAction.allCases.map { action in
            HotkeyDescriptor(
                id: action.rawValue,
                moduleID: id,
                moduleName: name,
                actionTitle: action.title,
                usesCarbonEngine: true
            )
        }
        for (idx, actionID) in Self.layoutHotkeyIDs.enumerated() {
            list.append(HotkeyDescriptor(
                id: actionID,
                moduleID: id,
                moduleName: name,
                actionTitle: "Restore Workspace Layout \(idx + 1)",
                usesCarbonEngine: true
            ))
        }
        return list
    }

    private let axQueue = DispatchQueue(label: "ai.minocorp.rig.window-manager.ax", qos: .userInteractive)
    private let restoreFrames = OSAllocatedUnfairLock(initialState: [UInt32: RestoreFrameEntry]())
    private let cycleTracker = OSAllocatedUnfairLock(initialState: [UInt32: CycleTrackEntry]())
    private let dragCheckInFlight = OSAllocatedUnfairLock(initialState: false)

    private var config: WindowManagerConfig = .defaultValue
    private weak var moduleContext: ModuleContext?

    private var appTerminateObserver: NSObjectProtocol?
    private var mouseDownMonitor: Any?
    private var dragMonitor: Any?
    private var mouseUpMonitor: Any?

    private var previewWindow: NSPanel?
    private var previewLabel: NSTextField?
    private var pendingEdgeAction: WindowSnapAction?
    private var pendingEdgeScreen: NSScreen?
    private var dragSnapshot: DragCaptureSnapshot?
    private var isDraggingWindow: Bool = false
    private var lastDragCheckTime: CFAbsoluteTime = 0

    public init() {}

    public func start(context: ModuleContext) async throws {
        moduleContext = context
        loadConfig(from: context.configStore)

        for action in WindowSnapAction.allCases {
            context.hotkeyRegistry.bindCarbonAction(id: action.rawValue) { [weak self] in
                self?.perform(action)
            }
        }
        for (idx, actionID) in Self.layoutHotkeyIDs.enumerated() {
            context.hotkeyRegistry.bindCarbonAction(id: actionID) { [weak self] in
                self?.restoreWorkspaceLayout(at: idx)
            }
        }

        installTerminationObserver()
        if config.snapOnDrag {
            installDragMonitors()
        }
    }

    public func stop() async {
        removeDragMonitors()
        removeTerminationObserver()
        hideSnapPreview()
    }

    public func reloadConfig(context: ModuleContext) async {
        loadConfig(from: context.configStore)
        if config.snapOnDrag {
            installDragMonitors()
        } else {
            removeDragMonitors()
            hideSnapPreview()
        }
    }

    private func loadConfig(from store: ConfigStore) {
        config = store.decodeModuleConfig(WindowManagerConfig.self, moduleID: id, default: .defaultValue)
    }

    private func saveConfig(_ updated: WindowManagerConfig, to store: ConfigStore) {
        config = updated
        store.encodeModuleConfig(updated, moduleID: id)
    }

    // MARK: - Termination Pruning

    private func installTerminationObserver() {
        removeTerminationObserver()
        appTerminateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            let pid = app.processIdentifier
            Task { @MainActor [weak self] in
                self?.pruneCache(for: pid)
            }
        }
    }

    private func removeTerminationObserver() {
        if let obs = appTerminateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            appTerminateObserver = nil
        }
    }

    private func pruneCache(for pid: pid_t) {
        let removedIDs = restoreFrames.withLock { store -> [UInt32] in
            let ids = store.compactMap { $0.value.pid == pid ? $0.key : nil }
            for key in ids {
                store.removeValue(forKey: key)
            }
            return ids
        }
        if !removedIDs.isEmpty {
            cycleTracker.withLock { tracker in
                for key in removedIDs {
                    tracker.removeValue(forKey: key)
                }
            }
        }
    }

    // MARK: - Window Snapping

    public func perform(_ action: WindowSnapAction, targetScreen: NSScreen? = nil) {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }
        guard let frontApp = NSWorkspace.shared.frontmostApplication else { return }

        if let bundleID = frontApp.bundleIdentifier,
           config.excludedBundleIDs.contains(bundleID) {
            return
        }

        let gap = CGFloat(max(0, min(24, config.gap)))
        let cyclingEnabled = config.repeatedHotkeyCycling
        let screenRects = Self.makeAXScreenRects(from: screens)
        let explicitScreenIndex: Int? = targetScreen.flatMap { target in
            screens.firstIndex(where: { $0 == target })
        }

        // Never call AXUIElement off main thread for Rig's own process.
        if frontApp.processIdentifier == getpid() {
            snapOwnWindow(
                action: action,
                gap: gap,
                cyclingEnabled: cyclingEnabled,
                screens: screens,
                screenRects: screenRects,
                explicitScreenIndex: explicitScreenIndex
            )
            return
        }

        let targetPID = frontApp.processIdentifier
        let framesStore = restoreFrames
        let cycles = cycleTracker
        axQueue.async {
            Self.applySnap(
                pid: targetPID,
                action: action,
                gap: gap,
                cyclingEnabled: cyclingEnabled,
                screenRects: screenRects,
                explicitScreenIndex: explicitScreenIndex,
                restoreFrames: framesStore,
                cycleTracker: cycles
            )
        }
    }

    private func snapOwnWindow(
        action: WindowSnapAction,
        gap: CGFloat,
        cyclingEnabled: Bool,
        screens: [NSScreen],
        screenRects: [(visible: CGRect, full: CGRect)],
        explicitScreenIndex: Int?
    ) {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        let primaryHeight = screens[0].frame.height
        let curAppKit = window.frame
        let curAX = Self.appKitToAX(curAppKit, primaryHeight: primaryHeight)
        let windowKey = UInt32(bitPattern: Int32(truncatingIfNeeded: window.windowNumber))

        if action == .restore {
            _ = cycleTracker.withLock { $0.removeValue(forKey: windowKey) }
            guard let entry = restoreFrames.withLock({ $0.removeValue(forKey: windowKey) }) else { return }
            let targetAppKit = Self.axToAppKit(entry.frame, primaryHeight: primaryHeight)
            window.setFrame(targetAppKit, display: true, animate: true)
            return
        }

        restoreFrames.withLock { store in
            if store[windowKey] == nil {
                store[windowKey] = RestoreFrameEntry(pid: getpid(), frame: curAX)
            }
        }

        let resolvedAction = Self.resolveEffectiveAction(
            requested: action,
            windowKey: windowKey,
            currentFrame: curAX,
            cyclingEnabled: cyclingEnabled,
            cycleTracker: cycleTracker
        )

        let currentIndex = explicitScreenIndex ?? Self.screenIndex(for: curAX, in: screenRects)
        let visible = screenRects[currentIndex].visible

        let targetAX: CGRect
        switch resolvedAction {
        case .nextDisplay, .previousDisplay:
            guard screenRects.count > 1 else { return }
            let delta = resolvedAction == .nextDisplay ? 1 : -1
            let nextIndex = (currentIndex + delta + screenRects.count) % screenRects.count
            targetAX = Self.computeDisplayMoveFrame(currentFrame: curAX, from: visible, to: screenRects[nextIndex].visible, gap: gap)
        default:
            targetAX = Self.computeTargetFrame(action: resolvedAction, in: visible, gap: gap, currentSize: curAX.size)
        }

        Self.recordCycleResult(
            requested: action,
            effective: resolvedAction,
            windowKey: windowKey,
            appliedFrame: targetAX,
            cyclingEnabled: cyclingEnabled,
            cycleTracker: cycleTracker
        )

        let targetAppKit = Self.axToAppKit(targetAX, primaryHeight: primaryHeight)
        window.setFrame(targetAppKit, display: true, animate: true)
    }

    private nonisolated static func applySnap(
        pid: pid_t,
        action: WindowSnapAction,
        gap: CGFloat,
        cyclingEnabled: Bool,
        screenRects: [(visible: CGRect, full: CGRect)],
        explicitScreenIndex: Int?,
        restoreFrames: OSAllocatedUnfairLock<[UInt32: RestoreFrameEntry]>,
        cycleTracker: OSAllocatedUnfairLock<[UInt32: CycleTrackEntry]>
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
            _ = cycleTracker.withLock { $0.removeValue(forKey: windowKey) }
            guard let entry = restoreFrames.withLock({ $0.removeValue(forKey: windowKey) }) else {
                return
            }
            withEnhancedUISuspended(appElement: appElement) {
                writeWindowFrame(windowElement, frame: entry.frame)
            }
            return
        }

        restoreFrames.withLock { store in
            if store[windowKey] == nil {
                store[windowKey] = RestoreFrameEntry(pid: pid, frame: currentFrame)
            }
        }

        let resolvedAction = resolveEffectiveAction(
            requested: action,
            windowKey: windowKey,
            currentFrame: currentFrame,
            cyclingEnabled: cyclingEnabled,
            cycleTracker: cycleTracker
        )

        let currentIndex = explicitScreenIndex ?? screenIndex(for: currentFrame, in: screenRects)
        let visible = screenRects[currentIndex].visible

        let targetFrame: CGRect
        switch resolvedAction {
        case .nextDisplay, .previousDisplay:
            guard screenRects.count > 1 else { return }
            let delta = resolvedAction == .nextDisplay ? 1 : -1
            let nextIndex = (currentIndex + delta + screenRects.count) % screenRects.count
            targetFrame = computeDisplayMoveFrame(
                currentFrame: currentFrame,
                from: visible,
                to: screenRects[nextIndex].visible,
                gap: gap
            )
        default:
            targetFrame = computeTargetFrame(action: resolvedAction, in: visible, gap: gap, currentSize: currentFrame.size)
        }

        withEnhancedUISuspended(appElement: appElement) {
            writeWindowFrame(windowElement, frame: targetFrame)
        }

        let finalFrame = readWindowFrame(windowElement) ?? targetFrame
        recordCycleResult(
            requested: action,
            effective: resolvedAction,
            windowKey: windowKey,
            appliedFrame: finalFrame,
            cyclingEnabled: cyclingEnabled,
            cycleTracker: cycleTracker
        )
    }

    private nonisolated static func resolveEffectiveAction(
        requested: WindowSnapAction,
        windowKey: UInt32,
        currentFrame: CGRect,
        cyclingEnabled: Bool,
        cycleTracker: OSAllocatedUnfairLock<[UInt32: CycleTrackEntry]>
    ) -> WindowSnapAction {
        guard cyclingEnabled, let sequence = requested.cycleSequence else {
            return requested
        }
        let now = CFAbsoluteTimeGetCurrent()
        return cycleTracker.withLock { store in
            guard let prev = store[windowKey], prev.baseAction == requested else {
                return sequence[0]
            }
            let recent = (now - prev.timestamp) < 2.5
            let stillAligned = framesApproximatelyEqual(currentFrame, prev.appliedFrame, tolerance: 24)
            guard recent || stillAligned else {
                return sequence[0]
            }
            let nextIndex = (prev.stepIndex + 1) % sequence.count
            return sequence[nextIndex]
        }
    }

    private nonisolated static func recordCycleResult(
        requested: WindowSnapAction,
        effective: WindowSnapAction,
        windowKey: UInt32,
        appliedFrame: CGRect,
        cyclingEnabled: Bool,
        cycleTracker: OSAllocatedUnfairLock<[UInt32: CycleTrackEntry]>
    ) {
        guard cyclingEnabled, let sequence = requested.cycleSequence,
              let idx = sequence.firstIndex(of: effective) else {
            _ = cycleTracker.withLock { $0.removeValue(forKey: windowKey) }
            return
        }
        let entry = CycleTrackEntry(
            baseAction: requested,
            stepIndex: idx,
            appliedFrame: appliedFrame,
            timestamp: CFAbsoluteTimeGetCurrent()
        )
        cycleTracker.withLock { $0[windowKey] = entry }
    }

    private nonisolated static func framesApproximatelyEqual(_ a: CGRect, _ b: CGRect, tolerance: CGFloat) -> Bool {
        abs(a.origin.x - b.origin.x) <= tolerance
            && abs(a.origin.y - b.origin.y) <= tolerance
            && abs(a.size.width - b.size.width) <= tolerance
            && abs(a.size.height - b.size.height) <= tolerance
    }

    private nonisolated static func computeDisplayMoveFrame(
        currentFrame: CGRect,
        from visible: CGRect,
        to nextVisible: CGRect,
        gap: CGFloat
    ) -> CGRect {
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

    private nonisolated static func computeTargetFrame(
        action: WindowSnapAction,
        in visible: CGRect,
        gap: CGFloat,
        currentSize: CGSize
    ) -> CGRect {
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

    // MARK: - AX Helpers (with AXEnhancedUserInterface Workaround)

    private nonisolated static func withEnhancedUISuspended(appElement: AXUIElement, body: () -> Void) {
        let attr = "AXEnhancedUserInterface" as CFString
        var enhancedRef: CFTypeRef?
        let wasEnhanced = AXUIElementCopyAttributeValue(appElement, attr, &enhancedRef) == .success
            && ((enhancedRef as? Bool) == true)

        if wasEnhanced {
            AXUIElementSetAttributeValue(appElement, attr, kCFBooleanFalse)
        }
        defer {
            if wasEnhanced {
                AXUIElementSetAttributeValue(appElement, attr, kCFBooleanTrue)
            }
        }
        body()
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
        guard AXValueGetValue(unsafeDowncast(posVal, to: AXValue.self), .cgPoint, &point),
              AXValueGetValue(unsafeDowncast(sizeVal, to: AXValue.self), .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: point, size: size)
    }

    private nonisolated static func writeWindowFrame(_ window: AXUIElement, frame: CGRect) {
        var origin = CGPoint(x: frame.origin.x.rounded(), y: frame.origin.y.rounded())
        var size = CGSize(width: max(100, frame.size.width.rounded()), height: max(80, frame.size.height.rounded()))

        if let posVal = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posVal)
        }
        if let sizeVal = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeVal)
        }
        // Second position pass resolves apps that clamp position until resized.
        if let posVal = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posVal)
        }
    }

    private static func makeAXScreenRects(from screens: [NSScreen]) -> [(visible: CGRect, full: CGRect)] {
        guard let primary = screens.first else { return [] }
        let primaryHeight = primary.frame.height
        return screens.map { screen in
            (
                visible: appKitToAX(screen.visibleFrame, primaryHeight: primaryHeight),
                full: appKitToAX(screen.frame, primaryHeight: primaryHeight)
            )
        }
    }

    private nonisolated static func appKitToAX(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.origin.x,
            y: primaryHeight - (rect.origin.y + rect.height),
            width: rect.width,
            height: rect.height
        )
    }

    private nonisolated static func axToAppKit(_ rect: CGRect, primaryHeight: CGFloat) -> NSRect {
        NSRect(
            x: rect.origin.x,
            y: primaryHeight - (rect.origin.y + rect.height),
            width: rect.width,
            height: rect.height
        )
    }

    private nonisolated static func screenIndex(
        for frame: CGRect,
        in screens: [(visible: CGRect, full: CGRect)]
    ) -> Int {
        let center = CGPoint(x: frame.midX, y: frame.midY)
        if let idx = screens.firstIndex(where: { $0.full.contains(center) }) {
            return idx
        }
        var bestIndex = 0
        var bestArea: CGFloat = -1
        for (idx, screen) in screens.enumerated() {
            let intersection = frame.intersection(screen.full)
            let area = intersection.isNull ? 0 : intersection.width * intersection.height
            if area > bestArea {
                bestArea = area
                bestIndex = idx
            }
        }
        return bestIndex
    }

    // MARK: - Saved Workspace Layouts

    public func captureWorkspaceLayout(named rawName: String, store: ConfigStore) {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let presetName = trimmed.isEmpty ? "Workspace \(config.savedLayouts.count + 1)" : trimmed
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }
        let screenRects = Self.makeAXScreenRects(from: screens)
        let excluded = Set(config.excludedBundleIDs)
        let myPID = getpid()

        let apps: [(pid: pid_t, bundleID: String, appName: String)] = NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular,
                  !app.isTerminated,
                  !app.isHidden,
                  app.processIdentifier != myPID,
                  let bundleID = app.bundleIdentifier,
                  bundleID != Bundle.main.bundleIdentifier,
                  !excluded.contains(bundleID) else {
                return nil
            }
            return (app.processIdentifier, bundleID, app.localizedName ?? bundleID)
        }

        axQueue.async { [weak self] in
            var specs: [WorkspaceWindowSpec] = []
            for app in apps {
                let appEl = AXUIElementCreateApplication(app.pid)
                AXUIElementSetMessagingTimeout(appEl, 0.25)
                var windowsRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &windowsRef) == .success,
                      let axWindows = windowsRef as? [AXUIElement] else {
                    continue
                }
                for winEl in axWindows {
                    AXUIElementSetMessagingTimeout(winEl, 0.2)
                    var roleRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(winEl, kAXRoleAttribute as CFString, &roleRef) == .success,
                       let role = roleRef as? String, role != (kAXWindowRole as String) {
                        continue
                    }
                    var minRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(winEl, kAXMinimizedAttribute as CFString, &minRef) == .success,
                       (minRef as? Bool) == true {
                        continue
                    }
                    guard let frame = Self.readWindowFrame(winEl),
                          frame.width >= 80, frame.height >= 80 else {
                        continue
                    }
                    let sIdx = Self.screenIndex(for: frame, in: screenRects)
                    let vis = screenRects[sIdx].visible
                    guard vis.width > 0, vis.height > 0 else { continue }
                    specs.append(WorkspaceWindowSpec(
                        bundleID: app.bundleID,
                        appName: app.appName,
                        screenIndex: sIdx,
                        xRatio: Double((frame.minX - vis.minX) / vis.width),
                        yRatio: Double((frame.minY - vis.minY) / vis.height),
                        widthRatio: Double(frame.width / vis.width),
                        heightRatio: Double(frame.height / vis.height)
                    ))
                }
            }

            Task { @MainActor [weak self] in
                guard let self else { return }
                guard !specs.isEmpty else {
                    HUDController.shared.show(symbol: "macwindow.badge.plus", title: "No Visible Windows")
                    return
                }
                var updated = self.config
                updated.savedLayouts.append(WorkspaceLayoutPreset(name: presetName, windows: specs))
                self.saveConfig(updated, to: store)
                HUDController.shared.show(
                    symbol: "rectangle.3.group",
                    title: "Saved \(presetName)",
                    subtitle: "\(specs.count) window\(specs.count == 1 ? "" : "s")"
                )
            }
        }
    }

    public func restoreWorkspaceLayout(at index: Int) {
        guard config.savedLayouts.indices.contains(index) else { return }
        restoreWorkspaceLayout(config.savedLayouts[index])
    }

    public func restoreWorkspaceLayout(_ preset: WorkspaceLayoutPreset) {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }
        let screenRects = Self.makeAXScreenRects(from: screens)

        var pidByBundle: [String: pid_t] = [:]
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            if let bid = app.bundleIdentifier, pidByBundle[bid] == nil {
                pidByBundle[bid] = app.processIdentifier
            }
        }

        let specs = preset.windows
        let presetName = preset.name
        let bundleToPID = pidByBundle

        axQueue.async {
            var grouped: [String: [WorkspaceWindowSpec]] = [:]
            for spec in specs {
                grouped[spec.bundleID, default: []].append(spec)
            }

            var restoredCount = 0
            for (bundleID, appSpecs) in grouped {
                guard let pid = bundleToPID[bundleID] else { continue }
                let appEl = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(appEl, 0.35)
                var windowsRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &windowsRef) == .success,
                      let axWindows = windowsRef as? [AXUIElement] else {
                    continue
                }
                let standardWindows = axWindows.filter { win in
                    var roleRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(win, kAXRoleAttribute as CFString, &roleRef) == .success,
                       let role = roleRef as? String {
                        return role == (kAXWindowRole as String)
                    }
                    return true
                }

                Self.withEnhancedUISuspended(appElement: appEl) {
                    for (idx, spec) in appSpecs.enumerated() where idx < standardWindows.count {
                        let win = standardWindows[idx]
                        AXUIElementSetMessagingTimeout(win, 0.3)
                        AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                        let sIdx = min(max(0, spec.screenIndex), screenRects.count - 1)
                        let vis = screenRects[sIdx].visible
                        let target = CGRect(
                            x: vis.minX + CGFloat(spec.xRatio) * vis.width,
                            y: vis.minY + CGFloat(spec.yRatio) * vis.height,
                            width: max(120, CGFloat(spec.widthRatio) * vis.width),
                            height: max(100, CGFloat(spec.heightRatio) * vis.height)
                        )
                        Self.writeWindowFrame(win, frame: target)
                        AXUIElementPerformAction(win, kAXRaiseAction as CFString)
                        restoredCount += 1
                    }
                }
            }

            let count = restoredCount
            Task { @MainActor in
                HUDController.shared.show(
                    symbol: "rectangle.3.group",
                    title: presetName,
                    subtitle: "Restored \(count) window\(count == 1 ? "" : "s")"
                )
            }
        }
    }

    public func deleteWorkspaceLayout(id presetID: String, store: ConfigStore) {
        var updated = config
        updated.savedLayouts.removeAll { $0.id == presetID }
        saveConfig(updated, to: store)
    }

    public func addExcludedBundleID(_ bundleID: String, store: ConfigStore) {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !config.excludedBundleIDs.contains(trimmed) else { return }
        var updated = config
        updated.excludedBundleIDs.append(trimmed)
        updated.excludedBundleIDs.sort()
        saveConfig(updated, to: store)
    }

    public func removeExcludedBundleID(_ bundleID: String, store: ConfigStore) {
        var updated = config
        updated.excludedBundleIDs.removeAll { $0 == bundleID }
        saveConfig(updated, to: store)
    }

    // MARK: - Throttled Drag-to-Edge Snap (9 Zones, Titlebar-Verified)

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
        pendingEdgeScreen = nil
        dragSnapshot = nil
        isDraggingWindow = false
    }

    private func captureDragStartWindow() {
        dragSnapshot = nil
        isDraggingWindow = false
        pendingEdgeAction = nil
        pendingEdgeScreen = nil
        lastDragCheckTime = 0

        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              frontApp.processIdentifier != getpid(),
              !(frontApp.bundleIdentifier.map { config.excludedBundleIDs.contains($0) } ?? false) else {
            return
        }

        let screens = NSScreen.screens
        guard let primaryHeight = screens.first?.frame.height else { return }
        let mouseAppKit = NSEvent.mouseLocation
        let mouseAX = CGPoint(x: mouseAppKit.x, y: primaryHeight - mouseAppKit.y)
        let modifierWindowDrag = NSEvent.modifierFlags.contains([.control, .command])
        let pid = frontApp.processIdentifier

        axQueue.async { [weak self] in
            let appEl = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appEl, 0.12)
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &ref) == .success,
                  let winRef = ref else {
                return
            }
            let winEl = unsafeDowncast(winRef, to: AXUIElement.self)
            guard let frame = Self.readWindowFrame(winEl) else { return }

            var wid: CGWindowID = kCGNullWindowID
            let key: UInt32 = RigAXGetWindowID(winEl, &wid) ? wid : UInt32(bitPattern: pid)

            // Verify the click originated in the titlebar/chrome region (or Ctrl+Cmd window drag)
            // and NOT inside a text editor / web content selection area.
            let inHorizontal = mouseAX.x >= frame.minX && mouseAX.x <= frame.maxX
            let titlebarBand = min(72, max(44, frame.height * 0.14))
            let inTopChrome = inHorizontal && mouseAX.y >= frame.minY - 2 && mouseAX.y <= frame.minY + titlebarBand

            var hitTextElement = false
            if !modifierWindowDrag && inHorizontal && !inTopChrome {
                var hitEl: AXUIElement?
                if AXUIElementCopyElementAtPosition(appEl, Float(mouseAX.x), Float(mouseAX.y), &hitEl) == .success,
                   let hit = hitEl {
                    var roleRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(hit, kAXRoleAttribute as CFString, &roleRef) == .success,
                       let role = roleRef as? String {
                        let nonDraggableRoles: Set<String> = [
                            kAXTextAreaRole as String,
                            kAXTextFieldRole as String,
                            kAXStaticTextRole as String,
                            kAXScrollAreaRole as String,
                            "AXWebArea"
                        ]
                        hitTextElement = nonDraggableRoles.contains(role)
                    }
                }
            }

            let titlebarHit = modifierWindowDrag || inTopChrome || !hitTextElement
            let snapshot = DragCaptureSnapshot(
                pid: pid,
                windowID: key,
                startFrame: frame,
                titlebarHit: titlebarHit
            )
            Task { @MainActor [weak self] in
                self?.dragSnapshot = snapshot
            }
        }
    }

    private func handleMouseDrag() {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastDragCheckTime >= 0.06 else { return } // >= 60ms throttle
        lastDragCheckTime = now

        let loc = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(loc) }) else {
            pendingEdgeAction = nil
            pendingEdgeScreen = nil
            hideSnapPreview()
            return
        }

        if !isDraggingWindow, let snapshot = dragSnapshot, snapshot.titlebarHit {
            let alreadyInFlight = dragCheckInFlight.withLock { flag -> Bool in
                if flag { return true }
                flag = true
                return false
            }
            if !alreadyInFlight {
                let inFlightLock = dragCheckInFlight
                axQueue.async { [weak self] in
                    defer { inFlightLock.withLock { $0 = false } }
                    let appEl = AXUIElementCreateApplication(snapshot.pid)
                    AXUIElementSetMessagingTimeout(appEl, 0.08)
                    var ref: CFTypeRef?
                    guard AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &ref) == .success,
                          let winRef = ref else {
                        return
                    }
                    let winEl = unsafeDowncast(winRef, to: AXUIElement.self)
                    guard let current = Self.readWindowFrame(winEl) else { return }

                    let moved = hypot(current.origin.x - snapshot.startFrame.origin.x,
                                      current.origin.y - snapshot.startFrame.origin.y)
                    let sizeDeltaW = abs(current.width - snapshot.startFrame.width)
                    let sizeDeltaH = abs(current.height - snapshot.startFrame.height)

                    // Window must actually be moving (not resizing and not text-selecting).
                    if moved > 6 && sizeDeltaW < 2 && sizeDeltaH < 2 {
                        Task { @MainActor [weak self] in
                            self?.isDraggingWindow = true
                        }
                    }
                }
            }
        }

        guard isDraggingWindow else {
            pendingEdgeAction = nil
            pendingEdgeScreen = nil
            hideSnapPreview()
            return
        }

        let action = Self.detectEdgeSnapZone(cursorAppKit: loc, screenVisibleFrame: screen.visibleFrame)
        if let action {
            pendingEdgeAction = action
            pendingEdgeScreen = screen
            showSnapPreview(action: action, on: screen)
        } else {
            pendingEdgeAction = nil
            pendingEdgeScreen = nil
            hideSnapPreview()
        }
    }

    private func handleMouseUp() {
        let shouldSnap = isDraggingWindow
        let action = pendingEdgeAction
        let targetScreen = pendingEdgeScreen
        isDraggingWindow = false
        dragSnapshot = nil
        pendingEdgeAction = nil
        pendingEdgeScreen = nil
        hideSnapPreview()

        if shouldSnap, let action {
            perform(action, targetScreen: targetScreen)
        }
    }

    /// 9+ drag zones: 4 corners (quarters), left/right half, top maximize, and bottom thirds (left/center/right).
    private static func detectEdgeSnapZone(cursorAppKit loc: NSPoint, screenVisibleFrame frame: NSRect) -> WindowSnapAction? {
        let edgeThreshold: CGFloat = 14
        let cornerZone: CGFloat = 76

        let nearLeft = loc.x <= frame.minX + edgeThreshold
        let nearRight = loc.x >= frame.maxX - edgeThreshold
        let nearTop = loc.y >= frame.maxY - edgeThreshold
        let nearBottom = loc.y <= frame.minY + edgeThreshold

        // 4 corners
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

        // Left / Right Halves
        if nearLeft { return .leftHalf }
        if nearRight { return .rightHalf }

        // Top Maximize
        if nearTop { return .maximize }

        // Bottom edge: Left Third / Center Third / Right Third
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

    private func showSnapPreview(action: WindowSnapAction, on screen: NSScreen) {
        guard let primaryHeight = NSScreen.screens.first?.frame.height else { return }
        let gap = CGFloat(max(0, min(24, config.gap)))
        let visibleAX = Self.appKitToAX(screen.visibleFrame, primaryHeight: primaryHeight)
        let targetAX = Self.computeTargetFrame(action: action, in: visibleAX, gap: gap, currentSize: visibleAX.size)
        let previewRect = Self.axToAppKit(targetAX, primaryHeight: primaryHeight)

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
            p.hasShadow = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

            let box = NSView(frame: NSRect(origin: .zero, size: previewRect.size))
            box.autoresizingMask = [.width, .height]
            box.wantsLayer = true
            box.layer?.cornerRadius = 12
            box.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
            box.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.75).cgColor
            box.layer?.borderWidth = 2

            let label = NSTextField(labelWithString: action.title)
            label.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
            label.textColor = .white
            label.alignment = .center
            label.wantsLayer = true
            label.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor
            label.layer?.cornerRadius = 8
            label.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: box.centerXAnchor),
                label.centerYAnchor.constraint(equalTo: box.centerYAnchor),
                label.widthAnchor.constraint(greaterThanOrEqualToConstant: 112),
                label.heightAnchor.constraint(equalToConstant: 26)
            ])

            p.contentView = box
            self.previewWindow = p
            self.previewLabel = label
            return p
        }()

        previewLabel?.stringValue = "  \(action.title)  "
        if panel.frame != previewRect {
            panel.setFrame(previewRect, display: true, animate: panel.isVisible)
        }
        panel.orderFrontRegardless()
    }

    private func hideSnapPreview() {
        previewWindow?.orderOut(nil)
    }

    // MARK: - Settings View

    public func makeSettingsView(context: ModuleContext) -> AnyView {
        AnyView(WindowManagerSettingsView(module: self, context: context))
    }
}

private struct WindowManagerSettingsView: View {
    let module: WindowManagerModule
    let context: ModuleContext

    @State private var newLayoutName: String = ""

    private var config: WindowManagerConfig {
        context.configStore.decodeModuleConfig(
            WindowManagerConfig.self,
            moduleID: RigModuleID.windowManager,
            default: .defaultValue
        )
    }

    private func updateConfig(_ mutate: (inout WindowManagerConfig) -> Void) {
        var copy = config
        mutate(&copy)
        context.configStore.encodeModuleConfig(copy, moduleID: RigModuleID.windowManager)
    }

    private var runningApps: [(bundleID: String, name: String)] {
        let excluded = Set(config.excludedBundleIDs)
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular,
                  let bid = app.bundleIdentifier,
                  bid != Bundle.main.bundleIdentifier,
                  !excluded.contains(bid),
                  seen.insert(bid).inserted else {
                return nil
            }
            return (bid, app.localizedName ?? bid)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupedSection("Behavior") {
                SettingsRow(
                    "Snap when dragging windows to screen edges",
                    subtitle: "9 zones across corners, sides, top maximize, and bottom thirds."
                ) {
                    Toggle("", isOn: Binding(
                        get: { config.snapOnDrag },
                        set: { enabled in updateConfig { $0.snapOnDrag = enabled } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                InsetDivider()
                SettingsRow(
                    "Repeated hotkey cycling",
                    subtitle: "Press Left or Right Half again to cycle 1/2 → 2/3 → 1/3."
                ) {
                    Toggle("", isOn: Binding(
                        get: { config.repeatedHotkeyCycling },
                        set: { enabled in updateConfig { $0.repeatedHotkeyCycling = enabled } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                InsetDivider()
                SettingsRow("Window gap") {
                    HStack(spacing: 10) {
                        Slider(
                            value: Binding(
                                get: { config.gap },
                                set: { val in updateConfig { $0.gap = val.rounded() } }
                            ),
                            in: 0...24,
                            step: 2
                        )
                        .frame(width: 120)
                        Text("\(Int(config.gap)) px")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 38, alignment: .trailing)
                    }
                }
            }

            GroupedSection("Workspace Layouts") {
                SettingsRow("Save current arrangement", subtitle: "Captures visible windows as relative screen ratios.") {
                    HStack(spacing: 8) {
                        TextField("Layout name", text: $newLayoutName)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 140)
                        Button("Capture") {
                            module.captureWorkspaceLayout(named: newLayoutName, store: context.configStore)
                            newLayoutName = ""
                        }
                    }
                }

                ForEach(Array(config.savedLayouts.enumerated()), id: \.element.id) { idx, preset in
                    InsetDivider()
                    SettingsRow(
                        preset.name,
                        subtitle: "\(preset.windows.count) window\(preset.windows.count == 1 ? "" : "s")"
                            + (idx < 3 ? " • Hotkey Slot \(idx + 1)" : "")
                    ) {
                        HStack(spacing: 8) {
                            if idx < 3 {
                                let actionID = "windowManager.layout\(idx + 1)"
                                KeycapRecorder(
                                    spec: Binding(
                                        get: { context.configStore.hotkey(for: actionID) },
                                        set: { context.hotkeyRegistry.updateShortcut($0, for: actionID) }
                                    ),
                                    host: context.host,
                                    conflictText: context.hotkeyRegistry.conflictDescription(for: actionID)
                                )
                            }
                            Button("Restore") {
                                module.restoreWorkspaceLayout(preset)
                            }
                            Button(role: .destructive) {
                                module.deleteWorkspaceLayout(id: preset.id, store: context.configStore)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }

            GroupedSection("Excluded Apps") {
                SettingsRow("Ignore snapping for selected apps") {
                    HStack(spacing: 8) {
                        Menu("Add Running App") {
                            if runningApps.isEmpty {
                                Text("No eligible apps")
                            } else {
                                ForEach(runningApps, id: \.bundleID) { app in
                                    Button(app.name) {
                                        module.addExcludedBundleID(app.bundleID, store: context.configStore)
                                    }
                                }
                            }
                        }
                        .frame(width: 140)
                    }
                }

                ForEach(config.excludedBundleIDs, id: \.self) { bundleID in
                    InsetDivider()
                    SettingsRow(bundleID) {
                        Button("Remove") {
                            module.removeExcludedBundleID(bundleID, store: context.configStore)
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                    }
                }
            }

            shortcutGroup("Halves, Maximize & Displays", actions: [
                .leftHalf, .rightHalf, .topHalf, .bottomHalf,
                .maximize, .almostMaximize, .center, .restore,
                .nextDisplay, .previousDisplay
            ])

            shortcutGroup("Quarters & Thirds", actions: [
                .topLeftQuarter, .topRightQuarter, .bottomLeftQuarter, .bottomRightQuarter,
                .leftThird, .centerThird, .rightThird, .leftTwoThirds, .rightTwoThirds
            ])

            shortcutGroup("Sixths", actions: [
                .topLeftSixth, .topCenterSixth, .topRightSixth,
                .bottomLeftSixth, .bottomCenterSixth, .bottomRightSixth
            ])
        }
    }

    private func shortcutGroup(_ title: String, actions: [WindowSnapAction]) -> some View {
        GroupedSection(title) {
            ForEach(Array(actions.enumerated()), id: \.element.rawValue) { idx, action in
                if idx > 0 { InsetDivider() }
                SettingsRow(action.title) {
                    KeycapRecorder(
                        spec: Binding(
                            get: { context.configStore.hotkey(for: action.rawValue) },
                            set: { context.hotkeyRegistry.updateShortcut($0, for: action.rawValue) }
                        ),
                        host: context.host,
                        conflictText: context.hotkeyRegistry.conflictDescription(for: action.rawValue)
                    )
                }
            }
        }
    }
}
