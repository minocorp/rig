import AppKit
@preconcurrency import ApplicationServices
import Carbon.HIToolbox
import CoreKit
import CoreUI
import Observation
import os
import SwiftUI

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

    public var title: LocalizedStringResource {
        switch self {
        case .leftHalf: return "Left half"
        case .rightHalf: return "Right half"
        case .topHalf: return "Top half"
        case .bottomHalf: return "Bottom half"
        case .topLeftQuarter: return "Top-left quarter"
        case .topRightQuarter: return "Top-right quarter"
        case .bottomLeftQuarter: return "Bottom-left quarter"
        case .bottomRightQuarter: return "Bottom-right quarter"
        case .leftThird: return "Left third"
        case .centerThird: return "Center third"
        case .rightThird: return "Right third"
        case .leftTwoThirds: return "Left two-thirds"
        case .rightTwoThirds: return "Right two-thirds"
        case .topLeftSixth: return "Top-left sixth"
        case .topCenterSixth: return "Top-center sixth"
        case .topRightSixth: return "Top-right sixth"
        case .bottomLeftSixth: return "Bottom-left sixth"
        case .bottomCenterSixth: return "Bottom-center sixth"
        case .bottomRightSixth: return "Bottom-right sixth"
        case .maximize: return "Maximize"
        case .almostMaximize: return "Almost maximize"
        case .center: return "Center"
        case .restore: return "Restore"
        case .nextDisplay: return "Next display"
        case .previousDisplay: return "Previous display"
        }
    }

    /// Nil for the sixths: their old defaults collided with Keep Awake and Copy Text, and
    /// repeating a quarter shortcut reaches the corner ones.
    public var defaultHotkey: HotkeySpec? {
        let ctrlOpt = ["control", "option"]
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
        case .topLeftSixth, .topCenterSixth, .topRightSixth,
             .bottomLeftSixth, .bottomCenterSixth, .bottomRightSixth: return nil
        case .maximize: return HotkeySpec(keyCode: UInt32(kVK_Return), modifiers: ctrlOpt)
        case .almostMaximize: return HotkeySpec(keyCode: UInt32(kVK_ANSI_M), modifiers: ctrlOpt)
        case .center: return HotkeySpec(keyCode: UInt32(kVK_ANSI_C), modifiers: ctrlOpt)
        case .restore: return HotkeySpec(keyCode: UInt32(kVK_Delete), modifiers: ctrlOpt)
        case .nextDisplay: return HotkeySpec(keyCode: UInt32(kVK_RightArrow), modifiers: ctrlOptCmd)
        case .previousDisplay: return HotkeySpec(keyCode: UInt32(kVK_LeftArrow), modifiers: ctrlOptCmd)
        }
    }

    /// The part of the screen the window fills, for the picture next to the shortcut. Nil
    /// when the result depends on where the window was.
    var region: CGRect? {
        switch self {
        case .center, .restore, .nextDisplay, .previousDisplay: return nil
        case .almostMaximize: return CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        default:
            let unit = CGRect(x: 0, y: 0, width: 1200, height: 1200)
            let frame = WindowGeometry.targetFrame(action: self, in: unit, gap: 0, currentSize: unit.size)
            return CGRect(
                x: frame.minX / unit.width,
                y: frame.minY / unit.height,
                width: frame.width / unit.width,
                height: frame.height / unit.height
            )
        }
    }

    var cycleSequence: [WindowSnapAction]? {
        switch self {
        case .leftHalf: return [.leftHalf, .leftTwoThirds, .leftThird]
        case .rightHalf: return [.rightHalf, .rightTwoThirds, .rightThird]
        case .topLeftQuarter: return [.topLeftQuarter, .topLeftSixth]
        case .topRightQuarter: return [.topRightQuarter, .topRightSixth]
        case .bottomLeftQuarter: return [.bottomLeftQuarter, .bottomLeftSixth]
        case .bottomRightQuarter: return [.bottomRightQuarter, .bottomRightSixth]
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

extension WorkspaceWindowSpec {
    /// Ratios from a hand-edited config stay finite and within a few screens, so a restore
    /// never writes NaN or absurd frames.
    func sanitized() -> WorkspaceWindowSpec {
        var copy = self
        copy.screenIndex = screenIndex.clamped(to: 0...64)
        copy.xRatio = xRatio.clamped(to: -4...4, nanDefault: 0)
        copy.yRatio = yRatio.clamped(to: -4...4, nanDefault: 0)
        copy.widthRatio = widthRatio.clamped(to: 0...4, nanDefault: 1)
        copy.heightRatio = heightRatio.clamped(to: 0...4, nanDefault: 1)
        return copy
    }
}

/// Decodes one element of a list, or nothing, so one malformed saved layout does not
/// drop the others.
private struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}

struct WindowManagerConfig: ModuleConfig {
    static let gapRange: ClosedRange<Double> = 0...24
    static let defaultGap: Double = 8

    var gap: Double = WindowManagerConfig.defaultGap
    var snapOnDrag = false
    var repeatedHotkeyCycling = true
    var excludedBundleIDs: [String] = []
    var savedLayouts: [WorkspaceLayoutPreset] = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.gap = try c.decodeIfPresent(Double.self, forKey: .gap) ?? Self.defaultGap
        self.snapOnDrag = try c.decodeIfPresent(Bool.self, forKey: .snapOnDrag) ?? false
        self.repeatedHotkeyCycling = try c.decodeIfPresent(Bool.self, forKey: .repeatedHotkeyCycling) ?? true
        self.excludedBundleIDs = try c.decodeIfPresent([String].self, forKey: .excludedBundleIDs) ?? []
        self.savedLayouts = try c.decodeIfPresent([Lossy<WorkspaceLayoutPreset>].self, forKey: .savedLayouts)?
            .compactMap(\.value) ?? []
    }

    /// The gap is clamped to the slider's range (W6) and layout ratios to finite values.
    func sanitized() -> WindowManagerConfig {
        var copy = self
        copy.gap = gap.clamped(to: Self.gapRange, nanDefault: Self.defaultGap)
        copy.savedLayouts = savedLayouts.map { preset in
            var preset = preset
            preset.windows = preset.windows.map { $0.sanitized() }
            return preset
        }
        return copy
    }

    /// Adds a bundle ID to the snap exclusions. Returns false for blanks and duplicates.
    @discardableResult
    mutating func addExcludedBundleID(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !excludedBundleIDs.contains(trimmed) else { return false }
        excludedBundleIDs.append(trimmed)
        excludedBundleIDs.sort()
        return true
    }
}

@MainActor
@Observable
public final class WindowManagerModule: UtilityModule {
    public static let descriptor = ModuleDescriptor(
        id: RigModuleID.windowManager,
        name: "Window Snapping",
        summary: "Move windows to halves, thirds and corners",
        symbolName: "rectangle.split.2x1",
        requiredPermissions: [.accessibility]
    )

    private static let layoutHotkeyIDs = [
        "windowManager.layout1",
        "windowManager.layout2",
        "windowManager.layout3"
    ]

    /// Saving a layout reads every app's windows; it stops after this long.
    private static let layoutCaptureDeadline: Duration = .seconds(2)
    /// No new app is started after this long when restoring a layout.
    private static let layoutRestoreBudget: Duration = .seconds(3)
    /// Mouse-down and drag probes must answer quickly or not at all.
    private static let dragProbeDeadline: Duration = .milliseconds(400)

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
                region: action.region
            )
        }
        for (idx, actionID) in Self.layoutHotkeyIDs.enumerated() {
            list.append(HotkeyDescriptor(
                id: actionID,
                moduleID: id,
                moduleName: name,
                actionTitle: "Restore layout \(idx + 1)"
            ))
        }
        return list
    }

    /// Shared by the main actor (own windows) and the AX queue (other apps).
    private let memory = OSAllocatedUnfairLock(initialState: SnapMemory())

    private var config = WindowManagerConfig()
    @ObservationIgnored private var runtime: ModuleRuntime?
    @ObservationIgnored private var dragMonitors: RuntimeHandle?

    @ObservationIgnored private var previewWindow: NSPanel?
    @ObservationIgnored private var previewLabel: NSTextField?
    @ObservationIgnored private var pendingEdgeAction: WindowSnapAction?
    @ObservationIgnored private var pendingEdgeScreen: NSScreen?
    @ObservationIgnored private var dragSnapshot: DragCaptureSnapshot?
    @ObservationIgnored private var isDraggingWindow = false
    @ObservationIgnored private var lastDragCheckTime: CFAbsoluteTime = 0
    /// Bumped on every mouse-down and mouse-up, so a late probe never applies to a newer drag.
    @ObservationIgnored private var dragGeneration: UInt64 = 0
    /// At most one probe of each kind waits on the AX queue (W4): a hung app must not
    /// queue a job per click and hold up the snap shortcuts behind them.
    @ObservationIgnored private var dragStartProbeBusy = false
    @ObservationIgnored private var dragMoveProbeBusy = false

    public init() {}

    public func start(_ rt: ModuleRuntime) async throws {
        runtime = rt
        config = rt.config.load(WindowManagerConfig.self)
        // State of a previous runtime; its monitors were removed when it closed.
        dragMonitors = nil
        dragStartProbeBusy = false
        dragMoveProbeBusy = false

        for action in WindowSnapAction.allCases {
            rt.hotkeys.bind(action.rawValue) { [weak self] in
                self?.perform(action)
            }
        }
        for (idx, actionID) in Self.layoutHotkeyIDs.enumerated() {
            rt.hotkeys.bind(actionID) { [weak self] in
                self?.restoreWorkspaceLayout(at: idx)
            }
        }

        let memory = self.memory
        rt.observe(.workspace, NSWorkspace.didTerminateApplicationNotification, "appTerminated") { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            memory.withLock { $0.forget(pid: pid) }
        }
        rt.every(.seconds(300), "pruneSnapMemory") { [weak self] in
            self?.pruneSnapMemory()
        }
        updateDragMonitors(rt)
    }

    public func willStop(_ rt: ModuleRuntime) async {
        removeDragMonitors()
        hideSnapPreview()
        runtime = nil
    }

    public func configDidChange(_ rt: ModuleRuntime) async {
        config = rt.config.load(WindowManagerConfig.self)
        updateDragMonitors(rt)
    }

    public func makeSettingsView(_ context: ModuleSettingsContext) -> AnyView {
        AnyView(WindowManagerSettingsView(module: self, context: context))
    }

    // MARK: Snapping

    public func perform(_ action: WindowSnapAction, targetScreen: NSScreen? = nil) {
        guard let rt = runtime, rt.isOpen else { return }
        let screens = NSScreen.screens
        guard !screens.isEmpty, let frontApp = NSWorkspace.shared.frontmostApplication else { return }

        if let bundleID = frontApp.bundleIdentifier, config.excludedBundleIDs.contains(bundleID) {
            return
        }

        let settings = SnapSettings(gap: WindowGeometry.gap(config.gap), cyclingEnabled: config.repeatedHotkeyCycling)
        let screenRects = WindowGeometry.screenRects(screens.map { ($0.frame, $0.visibleFrame) })
        let explicitScreenIndex = targetScreen.flatMap { target in screens.firstIndex(where: { $0 == target }) }

        if frontApp.processIdentifier == getpid() {
            snapOwnWindow(action: action, settings: settings, screens: screenRects, primaryHeight: screens[0].frame.height, explicitScreenIndex: explicitScreenIndex)
            return
        }

        let pid = frontApp.processIdentifier
        let memory = self.memory
        rt.task("snap") {
            await rt.ax.perform { session in
                WindowManagerAX.snap(
                    session,
                    pid: pid,
                    action: action,
                    settings: settings,
                    screens: screenRects,
                    explicitScreenIndex: explicitScreenIndex,
                    memory: memory
                )
            }
        }
    }

    /// Rig's own windows move through AppKit, not AX.
    private func snapOwnWindow(
        action: WindowSnapAction,
        settings: SnapSettings,
        screens: [ScreenRect],
        primaryHeight: CGFloat,
        explicitScreenIndex: Int?
    ) {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        let current = WindowGeometry.appKitToAX(window.frame, primaryHeight: primaryHeight)
        let key = UInt32(bitPattern: Int32(truncatingIfNeeded: window.windowNumber))
        let pid = getpid()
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
            window.setFrame(WindowGeometry.axToAppKit(frame, primaryHeight: primaryHeight), display: true, animate: true)
        case .move(let target, let effective):
            memory.withLock {
                $0.record(
                    requested: action,
                    effective: effective,
                    key: key,
                    pid: pid,
                    appliedFrame: target,
                    cyclingEnabled: settings.cyclingEnabled,
                    now: now
                )
            }
            window.setFrame(WindowGeometry.axToAppKit(target, primaryHeight: primaryHeight), display: true, animate: true)
        }
    }

    /// Drops snap state of windows that no longer exist (W7).
    private func pruneSnapMemory() {
        guard let rt = runtime, rt.isOpen else { return }
        let memory = self.memory
        rt.task("pruneSnapMemory") {
            let live = try? await rt.blocking("liveWindowIDs", coalesce: true) {
                WindowServer.liveWindowIDs()
            }
            guard rt.isOpen, let live else { return }
            let livePIDs = Set(RunningApps.byPID().keys)
            memory.withLock { $0.prune(liveWindowIDs: live, livePIDs: livePIDs) }
        }
    }

    // MARK: Layouts

    public func captureWorkspaceLayout(named rawName: String) {
        guard let rt = runtime, rt.isOpen else {
            showNotRunning()
            return
        }
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let presetName = trimmed.isEmpty ? String(localized: "Workspace \(config.savedLayouts.count + 1)") : trimmed
        let screenRects = WindowGeometry.screenRects(screens.map { ($0.frame, $0.visibleFrame) })
        let apps = layoutApps(excluding: Set(config.excludedBundleIDs))

        rt.task("captureLayout") { [weak self] in
            let specs = await rt.ax.perform(deadline: Self.layoutCaptureDeadline) { session in
                WindowManagerAX.captureLayout(session, apps: apps, screens: screenRects)
            }
            guard rt.isOpen, let self else { return }
            guard !specs.isEmpty else {
                HUDController.shared.show(symbol: "macwindow.badge.plus", title: "No Visible Windows")
                return
            }
            var updated = rt.config.load(WindowManagerConfig.self)
            updated.savedLayouts.append(WorkspaceLayoutPreset(name: presetName, windows: specs))
            self.config = updated.sanitized()
            rt.config.save(updated)
            HUDController.shared.show(
                symbol: "rectangle.3.group",
                title: "Saved \(presetName)",
                subtitle: "\(specs.count) windows"
            )
        }
    }

    /// Visible regular apps other than Rig and the excluded ones. `RunningApps` skips
    /// pid -1 and duplicate pids.
    private func layoutApps(excluding excluded: Set<String>) -> [LayoutApp] {
        let ownPID = getpid()
        let ownBundleID = Bundle.main.bundleIdentifier
        return RunningApps.map { app -> LayoutApp? in
            guard app.activationPolicy == .regular,
                  !app.isTerminated,
                  !app.isHidden,
                  app.processIdentifier != ownPID,
                  let bundleID = app.bundleIdentifier,
                  bundleID != ownBundleID,
                  !excluded.contains(bundleID) else {
                return nil
            }
            return LayoutApp(pid: app.processIdentifier, bundleID: bundleID, appName: app.localizedName ?? bundleID)
        }
        .values
        .sorted { $0.pid < $1.pid }
    }

    public func restoreWorkspaceLayout(at index: Int) {
        guard config.savedLayouts.indices.contains(index) else {
            NoticeController.shared.show(
                symbol: "rectangle.3.group",
                title: "No Layout \(index + 1)",
                detail: "This shortcut restores a saved window layout.",
                action: .init("Save Current Layout") { [weak self] in
                    self?.captureWorkspaceLayout(named: "")
                }
            )
            return
        }
        restoreWorkspaceLayout(config.savedLayouts[index])
    }

    public func restoreWorkspaceLayout(_ preset: WorkspaceLayoutPreset) {
        guard let rt = runtime, rt.isOpen else {
            showNotRunning()
            return
        }
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }
        let screenRects = WindowGeometry.screenRects(screens.map { ($0.frame, $0.visibleFrame) })
        let running = RunningApps.byPID().values
            .filter { !$0.isTerminated }
            .map { (bundleID: $0.bundleIdentifier, pid: $0.processIdentifier) }
        let groups = WindowGeometry.restoreGroups(preset.windows, pidByBundle: WindowGeometry.pidByBundle(running))
        let presetName = preset.name
        let budget = Self.layoutRestoreBudget

        rt.task("restoreLayout") {
            let count = await rt.ax.perform { session in
                WindowManagerAX.restoreLayout(
                    session,
                    groups: groups,
                    screens: screenRects,
                    deadline: ContinuousClock.now + budget
                )
            }
            guard rt.isOpen else { return }
            HUDController.shared.show(
                symbol: "rectangle.3.group",
                title: .verbatim(presetName),
                subtitle: "Restored \(count) windows"
            )
        }
    }

    private func showNotRunning() {
        NoticeController.shared.show(title: "Window Snapping Is Not Running")
    }

    // MARK: Snap on drag

    private func updateDragMonitors(_ rt: ModuleRuntime) {
        if config.snapOnDrag {
            installDragMonitors(rt)
        } else {
            removeDragMonitors()
            hideSnapPreview()
        }
    }

    private func installDragMonitors(_ rt: ModuleRuntime) {
        guard dragMonitors == nil, rt.isOpen else { return }
        var monitors: [Any] = []
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] _ in
            Task { @MainActor [weak self] in self?.captureDragStartWindow() }
        }) {
            monitors.append(monitor)
        }
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged, handler: { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleMouseDrag() }
        }) {
            monitors.append(monitor)
        }
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp, handler: { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleMouseUp() }
        }) {
            monitors.append(monitor)
        }
        // Global mouse monitors have no runtime API (the pointer lane does not carry left
        // button events); the runtime removes them when it closes.
        dragMonitors = rt.onClose { [weak self] in
            for monitor in monitors {
                NSEvent.removeMonitor(monitor)
            }
            self?.dragMonitors = nil
            self?.resetDragState()
        }
    }

    private func removeDragMonitors() {
        let handle = dragMonitors
        dragMonitors = nil
        handle?.cancel()
        resetDragState()
    }

    private func resetDragState() {
        pendingEdgeAction = nil
        pendingEdgeScreen = nil
        dragSnapshot = nil
        isDraggingWindow = false
        lastDragCheckTime = 0
        dragGeneration &+= 1
    }

    private func captureDragStartWindow() {
        resetDragState()
        guard let rt = runtime, rt.isOpen else { return }
        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              frontApp.processIdentifier != getpid(),
              !(frontApp.bundleIdentifier.map { config.excludedBundleIDs.contains($0) } ?? false) else {
            return
        }
        guard let primaryHeight = NSScreen.screens.first?.frame.height else { return }
        guard !dragStartProbeBusy else { return }

        let mouseAppKit = NSEvent.mouseLocation
        let mouse = CGPoint(x: mouseAppKit.x, y: primaryHeight - mouseAppKit.y)
        let modifierWindowDrag = NSEvent.modifierFlags.contains([.control, .command])
        let pid = frontApp.processIdentifier
        let generation = dragGeneration

        dragStartProbeBusy = true
        rt.task("dragStartProbe") { [weak self] in
            let snapshot = await rt.ax.perform(deadline: Self.dragProbeDeadline) { session in
                WindowManagerAX.probeDragStart(session, pid: pid, mouse: mouse, modifierWindowDrag: modifierWindowDrag)
            }
            guard let self else { return }
            self.dragStartProbeBusy = false
            guard rt.isOpen, self.dragGeneration == generation else { return }
            self.dragSnapshot = snapshot
        }
    }

    private func handleMouseDrag() {
        guard let rt = runtime, rt.isOpen else { return }
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastDragCheckTime >= 0.06 else { return }
        lastDragCheckTime = now

        let loc = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(loc) }) else {
            clearPendingEdge()
            return
        }

        if !isDraggingWindow, let snapshot = dragSnapshot, snapshot.titlebarHit, !dragMoveProbeBusy {
            dragMoveProbeBusy = true
            let generation = dragGeneration
            rt.task("dragMoveProbe") { [weak self] in
                let dragging = await rt.ax.perform(deadline: Self.dragProbeDeadline) { session in
                    WindowManagerAX.windowIsBeingDragged(session, snapshot: snapshot)
                }
                guard let self else { return }
                self.dragMoveProbeBusy = false
                guard rt.isOpen, dragging, self.dragGeneration == generation else { return }
                self.isDraggingWindow = true
            }
        }

        guard isDraggingWindow else {
            clearPendingEdge()
            return
        }

        if let action = WindowGeometry.edgeSnapZone(cursor: loc, visibleFrame: screen.visibleFrame) {
            pendingEdgeAction = action
            pendingEdgeScreen = screen
            showSnapPreview(action: action, on: screen)
        } else {
            clearPendingEdge()
        }
    }

    private func clearPendingEdge() {
        pendingEdgeAction = nil
        pendingEdgeScreen = nil
        hideSnapPreview()
    }

    private func handleMouseUp() {
        let shouldSnap = isDraggingWindow
        let action = pendingEdgeAction
        let targetScreen = pendingEdgeScreen
        resetDragState()
        hideSnapPreview()

        if shouldSnap, let action {
            perform(action, targetScreen: targetScreen)
        }
    }

    private func showSnapPreview(action: WindowSnapAction, on screen: NSScreen) {
        guard let primaryHeight = NSScreen.screens.first?.frame.height else { return }
        let gap = WindowGeometry.gap(config.gap)
        let visibleAX = WindowGeometry.appKitToAX(screen.visibleFrame, primaryHeight: primaryHeight)
        let targetAX = WindowGeometry.targetFrame(action: action, in: visibleAX, gap: gap, currentSize: visibleAX.size)
        let previewRect = WindowGeometry.axToAppKit(targetAX, primaryHeight: primaryHeight)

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

            let label = NSTextField(labelWithString: String(localized: action.title))
            label.font = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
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

        previewLabel?.stringValue = "  \(String(localized: action.title))  "
        if panel.frame != previewRect {
            panel.setFrame(previewRect, display: true, animate: panel.isVisible)
        }
        panel.orderFrontRegardless()
    }

    private func hideSnapPreview() {
        previewWindow?.orderOut(nil)
    }
}
