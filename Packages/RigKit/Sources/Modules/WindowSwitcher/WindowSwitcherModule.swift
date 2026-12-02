import AppKit
@preconcurrency import ApplicationServices
@preconcurrency import Carbon
@preconcurrency import ScreenCaptureKit
import SwiftUI
import CoreKit
import CoreUI
import PlatformCBridge
import os

public struct SwitchableWindow: Identifiable {
    public let id: String
    public let windowID: CGWindowID?
    public let pid: pid_t
    public let appName: String
    public let title: String
    public let isMinimized: Bool
    public let appIcon: NSImage?
    public let axElement: AXUIElement
    public var thumbnail: NSImage?
}

private struct SendableAXElement: @unchecked Sendable {
    let element: AXUIElement
}

private struct RawWindowRecord: Sendable {
    let id: String
    let windowID: CGWindowID?
    let pid: pid_t
    let appName: String
    let title: String
    let isMinimized: Bool
    let isOnScreen: Bool
    let zOrderRank: Int
    let appMRUTimestamp: CFAbsoluteTime
    let windowMRUTimestamp: CFAbsoluteTime
    let axBox: SendableAXElement
}

private struct WindowSwitcherConfig: Codable, Equatable, Sendable {
    var currentSpaceOnly: Bool
    var showMinimized: Bool
    var liveThumbnails: Bool

    static let defaultValue = WindowSwitcherConfig(
        currentSpaceOnly: false,
        showMinimized: true,
        liveThumbnails: false
    )

    init(currentSpaceOnly: Bool = false, showMinimized: Bool = true, liveThumbnails: Bool = false) {
        self.currentSpaceOnly = currentSpaceOnly
        self.showMinimized = showMinimized
        self.liveThumbnails = liveThumbnails
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.currentSpaceOnly = try c.decodeIfPresent(Bool.self, forKey: .currentSpaceOnly) ?? false
        self.showMinimized = try c.decodeIfPresent(Bool.self, forKey: .showMinimized) ?? true
        self.liveThumbnails = try c.decodeIfPresent(Bool.self, forKey: .liveThumbnails) ?? false
    }
}

private struct SwitcherTapState: Sendable {
    var isActive: Bool = false
    var isLoaded: Bool = false
    var sessionID: UInt64 = 0
    var pendingSteps: Int = 0
    var pendingCommitOnLoad: Bool = false
    var hasSearchQuery: Bool = false
    var cycleSpec: HotkeySpec? = HotkeySpec(keyCode: UInt32(kVK_Tab), modifiers: ["option"])
}

private struct CachedThumbnail {
    let image: NSImage
    let capturedAt: CFAbsoluteTime
}

@MainActor
public final class WindowSwitcherModule: UtilityModule {
    public static let cycleActionID = "windowSwitcher.cycle"

    public let id = RigModuleID.windowSwitcher
    public let name = "Window Switcher"
    public let summary = "AltTab-style window switcher with MRU ordering, search, and quick window actions"
    public let category: ModuleCategory = .windows
    public let symbolName = "square.stack.3d.forward.dottedline"
    public let keywords = ["alttab", "switcher", "windows", "tab", "mru", "thumbnails", "focus"]
    public let requiredPermissions: Set<SystemPermission> = [.accessibility]
    public let optionalPermissions: Set<SystemPermission> = [.screenRecording]

    public var defaultHotkeys: [String: HotkeySpec] {
        [
            Self.cycleActionID: HotkeySpec(keyCode: UInt32(kVK_Tab), modifiers: ["option"])
        ]
    }

    public var hotkeyDescriptors: [HotkeyDescriptor] {
        [
            HotkeyDescriptor(
                id: Self.cycleActionID,
                moduleID: id,
                moduleName: name,
                actionTitle: "Switch Windows",
                usesCarbonEngine: false
            )
        ]
    }

    private let axQueue = DispatchQueue(label: "ai.minocorp.rig.window-switcher.ax", qos: .userInteractive)
    private let panelController = FloatingPanelController<WindowSwitcherHUDView>()
    private let tapState = OSAllocatedUnfairLock(initialState: SwitcherTapState())

    private var config: WindowSwitcherConfig = .defaultValue
    private var allWindows: [SwitchableWindow] = []
    private var selectedIndex: Int = 0
    private var searchQuery: String = ""
    private var activeSessionID: UInt64 = 0
    private var thumbnailTask: Task<Void, Never>?
    private var thumbnailCache: [CGWindowID: CachedThumbnail] = [:]

    private var appMRUTimestamps: [pid_t: CFAbsoluteTime] = [:]
    private var windowMRUTimestamps: [CGWindowID: CFAbsoluteTime] = [:]
    private var activateObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?

    private weak var moduleContext: ModuleContext?

    public init() {}

    public func start(context: ModuleContext) async throws {
        moduleContext = context
        loadConfig(from: context.configStore)
        installWorkspaceObservers()

        if let front = NSWorkspace.shared.frontmostApplication {
            appMRUTimestamps[front.processIdentifier] = CFAbsoluteTimeGetCurrent()
        }

        let stateLock = tapState
        context.hotkeyRegistry.observeTapShortcut(id: Self.cycleActionID) { spec in
            stateLock.withLock { $0.cycleSpec = spec }
        }

        context.eventTap.setKeyHandler(id: "\(id).cycle", priority: 20) { [weak self] type, keyCode, flags, _ in
            guard let self else { return .passThrough }
            return self.handleTapEvent(type: type, keyCode: keyCode, flags: flags)
        }
    }

    public func stop() async {
        moduleContext?.hotkeyRegistry.removeTapShortcutObserver(id: Self.cycleActionID)
        moduleContext?.eventTap.setKeyHandler(id: "\(id).cycle", handler: nil)
        removeWorkspaceObservers()
        thumbnailTask?.cancel()
        thumbnailTask = nil
        dismiss(commit: false)
    }

    public func reloadConfig(context: ModuleContext) async {
        loadConfig(from: context.configStore)
    }

    private func loadConfig(from store: ConfigStore) {
        config = store.decodeModuleConfig(WindowSwitcherConfig.self, moduleID: id, default: .defaultValue)
    }

    // MARK: - Live MRU Tracking

    private func installWorkspaceObservers() {
        removeWorkspaceObservers()
        let nc = NSWorkspace.shared.notificationCenter
        activateObserver = nc.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            let pid = app.processIdentifier
            let now = CFAbsoluteTimeGetCurrent()
            Task { @MainActor [weak self] in
                self?.appMRUTimestamps[pid] = now
            }
        }

        terminateObserver = nc.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            let pid = app.processIdentifier
            Task { @MainActor [weak self] in
                self?.appMRUTimestamps.removeValue(forKey: pid)
            }
        }
    }

    private func removeWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        if let obs = activateObserver { nc.removeObserver(obs); activateObserver = nil }
        if let obs = terminateObserver { nc.removeObserver(obs); terminateObserver = nil }
    }

    // MARK: - Event Tap Handler (Nonisolated, Zero AppKit)

    private nonisolated func handleTapEvent(
        type: CGEventType,
        keyCode: UInt32,
        flags: CGEventFlags
    ) -> EventTapDecision {
        let modMask: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        let activeMods = flags.intersection(modMask)

        if type == .flagsChanged {
            let commitSession: UInt64? = tapState.withLock { state in
                guard state.isActive, let spec = state.cycleSpec else { return nil }
                let holdMods = spec.cgEventFlags.subtracting(.maskShift)
                guard !holdMods.isEmpty else { return nil }
                if !activeMods.contains(holdMods) {
                    state.isActive = false
                    if !state.isLoaded {
                        state.pendingCommitOnLoad = true
                    }
                    return state.sessionID
                }
                return nil
            }
            if let sid = commitSession {
                Task { @MainActor [weak self] in
                    self?.commitFromRelease(sessionID: sid)
                }
                return .swallow
            }
            return .passThrough
        }

        if type == .keyUp {
            let isActive = tapState.withLock { $0.isActive }
            return isActive ? .swallow : .passThrough
        }

        guard type == .keyDown else { return .passThrough }

        // Check if this key matches the user-configured cycle shortcut (forward or Shift-reversed).
        enum CycleAction {
            case none
            case begin(sessionID: UInt64, reverse: Bool)
            case step(reverse: Bool)
        }

        let cycleAction: CycleAction = tapState.withLock { state in
            guard let spec = state.cycleSpec, keyCode == spec.keyCode else { return .none }
            let required = spec.cgEventFlags
            let forwardMatch = activeMods == required
            let reverseMatch = !required.contains(.maskShift) && activeMods == required.union(.maskShift)
            let reverseTabWhileActive = state.isActive
                && keyCode == UInt32(kVK_Tab)
                && activeMods.contains(.maskShift)

            guard forwardMatch || reverseMatch || reverseTabWhileActive else {
                return .none
            }
            let reverse = reverseMatch || reverseTabWhileActive
            if !state.isActive {
                state.sessionID &+= 1
                state.isActive = true
                state.isLoaded = false
                state.pendingSteps = reverse ? -1 : 1
                state.pendingCommitOnLoad = false
                state.hasSearchQuery = false
                return .begin(sessionID: state.sessionID, reverse: reverse)
            } else {
                if !state.isLoaded {
                    state.pendingSteps += (reverse ? -1 : 1)
                }
                return .step(reverse: reverse)
            }
        }

        switch cycleAction {
        case .begin(let sid, let reverse):
            Task { @MainActor [weak self] in
                self?.beginCycle(sessionID: sid, reverse: reverse)
            }
            return .swallow
        case .step(let reverse):
            Task { @MainActor [weak self] in
                self?.stepSelection(reverse: reverse)
            }
            return .swallow
        case .none:
            break
        }

        let snapshot = tapState.withLock { $0 }
        guard snapshot.isActive else { return .passThrough }

        // Inside-HUD navigation & actions
        switch keyCode {
        case UInt32(kVK_Escape):
            if snapshot.hasSearchQuery {
                tapState.withLock { $0.hasSearchQuery = false }
                Task { @MainActor [weak self] in self?.clearSearchQuery() }
            } else {
                tapState.withLock {
                    $0.isActive = false
                    $0.pendingCommitOnLoad = false
                }
                Task { @MainActor [weak self] in self?.dismiss(commit: false) }
            }
            return .swallow

        case UInt32(kVK_Return), UInt32(kVK_ANSI_KeypadEnter):
            tapState.withLock {
                $0.isActive = false
                if !$0.isLoaded { $0.pendingCommitOnLoad = true }
            }
            let sid = snapshot.sessionID
            Task { @MainActor [weak self] in self?.commitFromRelease(sessionID: sid) }
            return .swallow

        case UInt32(kVK_Tab):
            let reverse = activeMods.contains(.maskShift)
            Task { @MainActor [weak self] in self?.stepSelection(reverse: reverse) }
            return .swallow

        case UInt32(kVK_DownArrow), UInt32(kVK_RightArrow):
            Task { @MainActor [weak self] in self?.stepSelection(reverse: false) }
            return .swallow

        case UInt32(kVK_UpArrow), UInt32(kVK_LeftArrow):
            Task { @MainActor [weak self] in self?.stepSelection(reverse: true) }
            return .swallow

        case UInt32(kVK_Delete):
            Task { @MainActor [weak self] in self?.backspaceSearchQuery() }
            return .swallow

        case UInt32(kVK_ANSI_W) where !snapshot.hasSearchQuery || activeMods.contains(.maskCommand):
            Task { @MainActor [weak self] in self?.closeSelectedWindow() }
            return .swallow

        case UInt32(kVK_ANSI_Q) where !snapshot.hasSearchQuery || activeMods.contains(.maskCommand):
            Task { @MainActor [weak self] in self?.quitSelectedApp() }
            return .swallow

        case UInt32(kVK_ANSI_M) where !snapshot.hasSearchQuery || activeMods.contains(.maskCommand):
            Task { @MainActor [weak self] in self?.toggleMinimizeSelectedWindow() }
            return .swallow

        default:
            // Type-to-search filter (swallow all regular keys while HUD is active so nothing leaks)
            if let char = Self.translateSearchChar(keyCode: keyCode) {
                tapState.withLock { $0.hasSearchQuery = true }
                Task { @MainActor [weak self] in self?.appendSearchChar(char) }
            }
            return .swallow
        }
    }

    private nonisolated static func translateSearchChar(keyCode: UInt32) -> String? {
        if keyCode == UInt32(kVK_Space) {
            return " "
        }
        var buf = [CChar](repeating: 0, count: 16)
        guard RigTranslateKeyCode(keyCode, &buf, 16) else { return nil }
        let bytes = buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        let raw = String(decoding: bytes, as: UTF8.self).lowercased()
        guard let first = raw.first, first.isLetter || first.isNumber || "-_./".contains(first) else {
            return nil
        }
        return String(first)
    }

    // MARK: - Window Discovery & Fast-Tap Safe Presentation

    private var filteredWindows: [SwitchableWindow] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return allWindows }
        return allWindows.filter { win in
            win.title.lowercased().contains(q) || win.appName.lowercased().contains(q)
        }
    }

    private func beginCycle(sessionID: UInt64, reverse: Bool) {
        activeSessionID = sessionID
        searchQuery = ""
        thumbnailTask?.cancel()
        thumbnailTask = nil

        let currentConfig = config
        let wantThumbnails = currentConfig.liveThumbnails && (moduleContext?.permissionCenter.screenRecordingGranted ?? false)
        let myPID = getpid()
        let myBundleID = Bundle.main.bundleIdentifier

        let appSnapshots: [(pid: pid_t, name: String)] = NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular,
                  !app.isTerminated,
                  app.processIdentifier != myPID,
                  app.bundleIdentifier != myBundleID else {
                return nil
            }
            return (app.processIdentifier, app.localizedName ?? "App")
        }

        let iconsByPID: [pid_t: NSImage] = Dictionary(
            uniqueKeysWithValues: NSWorkspace.shared.runningApplications.compactMap { app in
                guard let icon = app.icon else { return nil }
                return (app.processIdentifier, icon)
            }
        )

        let appMRU = appMRUTimestamps
        let winMRU = windowMRUTimestamps

        axQueue.async { [weak self] in
            let rawWindows = Self.collectWindowsInMRUOrder(
                apps: appSnapshots,
                currentSpaceOnly: currentConfig.currentSpaceOnly,
                showMinimized: currentConfig.showMinimized,
                appMRU: appMRU,
                windowMRU: winMRU
            )

            Task { @MainActor [weak self] in
                guard let self else { return }
                let state = self.tapState.withLock { st -> SwitcherTapState in
                    if st.sessionID == sessionID && st.isActive {
                        st.isLoaded = true
                    }
                    return st
                }

                // Discard stale async completion if another session started.
                guard state.sessionID == sessionID else { return }

                let now = CFAbsoluteTimeGetCurrent()
                let discovered: [SwitchableWindow] = rawWindows.map { item in
                    var cachedThumb: NSImage? = nil
                    if wantThumbnails, let wid = item.windowID, let cached = self.thumbnailCache[wid],
                       now - cached.capturedAt < 15.0 {
                        cachedThumb = cached.image
                    }
                    return SwitchableWindow(
                        id: item.id,
                        windowID: item.windowID,
                        pid: item.pid,
                        appName: item.appName,
                        title: item.title,
                        isMinimized: item.isMinimized,
                        appIcon: iconsByPID[item.pid],
                        axElement: item.axBox.element,
                        thumbnail: cachedThumb
                    )
                }

                guard !discovered.isEmpty else {
                    self.tapState.withLock {
                        if $0.sessionID == sessionID {
                            $0.isActive = false
                            $0.pendingCommitOnLoad = false
                        }
                    }
                    return
                }

                let count = discovered.count
                let steps = state.pendingSteps != 0 ? state.pendingSteps : (reverse ? -1 : 1)
                let resolvedIndex = count > 1
                    ? ((steps % count) + count) % count
                    : 0

                // Fast-tap fix: if modifier was ALREADY released before AX finished,
                // commit immediately without ever presenting the HUD.
                if !state.isActive {
                    if state.pendingCommitOnLoad {
                        self.tapState.withLock {
                            if $0.sessionID == sessionID { $0.pendingCommitOnLoad = false }
                        }
                        self.focusWindow(discovered[resolvedIndex])
                    }
                    return
                }

                self.allWindows = discovered
                self.selectedIndex = resolvedIndex
                self.renderHUD(thumbnails: wantThumbnails)

                if wantThumbnails {
                    self.startThumbnailCapture(sessionID: sessionID)
                }
            }
        }
    }

    private func commitFromRelease(sessionID: UInt64) {
        let wasLoaded = tapState.withLock { state -> Bool in
            guard state.sessionID == sessionID else { return false }
            return state.isLoaded
        }
        guard wasLoaded, activeSessionID == sessionID else {
            // Not loaded yet; beginCycle's completion will see pendingCommitOnLoad == true and focus directly.
            return
        }
        dismiss(commit: true)
    }

    private func stepSelection(reverse: Bool) {
        let visible = filteredWindows
        guard !visible.isEmpty else { return }
        let delta = reverse ? -1 : 1
        selectedIndex = (selectedIndex + delta + visible.count) % visible.count
        renderHUD(thumbnails: shouldShowThumbnails)
    }

    private func appendSearchChar(_ char: String) {
        searchQuery.append(char)
        let hasQuery = !searchQuery.isEmpty
        tapState.withLock { $0.hasSearchQuery = hasQuery }
        selectedIndex = 0
        renderHUD(thumbnails: shouldShowThumbnails)
    }

    private func backspaceSearchQuery() {
        guard !searchQuery.isEmpty else { return }
        searchQuery.removeLast()
        let hasQuery = !searchQuery.isEmpty
        tapState.withLock { $0.hasSearchQuery = hasQuery }
        selectedIndex = 0
        renderHUD(thumbnails: shouldShowThumbnails)
    }

    private func clearSearchQuery() {
        searchQuery = ""
        tapState.withLock { $0.hasSearchQuery = false }
        selectedIndex = 0
        renderHUD(thumbnails: shouldShowThumbnails)
    }

    private var shouldShowThumbnails: Bool {
        config.liveThumbnails && (moduleContext?.permissionCenter.screenRecordingGranted ?? false)
    }

    // MARK: - In-HUD Actions (Close, Quit, Minimize)

    private func closeSelectedWindow() {
        let visible = filteredWindows
        guard visible.indices.contains(selectedIndex) else { return }
        let target = visible[selectedIndex]
        let axBox = SendableAXElement(element: target.axElement)

        axQueue.async {
            AXUIElementSetMessagingTimeout(axBox.element, 0.25)
            var closeButtonRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(axBox.element, kAXCloseButtonAttribute as CFString, &closeButtonRef) == .success,
               let btn = closeButtonRef {
                AXUIElementPerformAction(unsafeDowncast(btn, to: AXUIElement.self), kAXPressAction as CFString)
            }
        }

        allWindows.removeAll { $0.id == target.id }
        adjustSelectionAfterMutation()
    }

    private func quitSelectedApp() {
        let visible = filteredWindows
        guard visible.indices.contains(selectedIndex) else { return }
        let target = visible[selectedIndex]
        if let app = NSRunningApplication(processIdentifier: target.pid) {
            _ = app.terminate()
        }
        allWindows.removeAll { $0.pid == target.pid }
        adjustSelectionAfterMutation()
    }

    private func toggleMinimizeSelectedWindow() {
        let visible = filteredWindows
        guard visible.indices.contains(selectedIndex) else { return }
        let target = visible[selectedIndex]
        let newState = !target.isMinimized
        let axBox = SendableAXElement(element: target.axElement)

        axQueue.async {
            AXUIElementSetMessagingTimeout(axBox.element, 0.25)
            AXUIElementSetAttributeValue(
                axBox.element,
                kAXMinimizedAttribute as CFString,
                newState ? kCFBooleanTrue : kCFBooleanFalse
            )
        }

        if newState && !config.showMinimized {
            allWindows.removeAll { $0.id == target.id }
        } else if let idx = allWindows.firstIndex(where: { $0.id == target.id }) {
            let old = allWindows[idx]
            allWindows[idx] = SwitchableWindow(
                id: old.id,
                windowID: old.windowID,
                pid: old.pid,
                appName: old.appName,
                title: old.title,
                isMinimized: newState,
                appIcon: old.appIcon,
                axElement: old.axElement,
                thumbnail: old.thumbnail
            )
        }
        adjustSelectionAfterMutation()
    }

    private func adjustSelectionAfterMutation() {
        let visible = filteredWindows
        if allWindows.isEmpty {
            dismiss(commit: false)
            return
        }
        if visible.isEmpty {
            selectedIndex = 0
        } else {
            selectedIndex = min(selectedIndex, visible.count - 1)
        }
        renderHUD(thumbnails: shouldShowThumbnails)
    }

    private func dismiss(commit: Bool) {
        tapState.withLock {
            $0.isActive = false
            $0.isLoaded = false
            $0.pendingSteps = 0
            $0.pendingCommitOnLoad = false
            $0.hasSearchQuery = false
        }
        thumbnailTask?.cancel()
        thumbnailTask = nil
        panelController.hide()

        let visible = filteredWindows
        if commit, visible.indices.contains(selectedIndex) {
            let chosen = visible[selectedIndex]
            focusWindow(chosen)
        }
        allWindows.removeAll()
        searchQuery = ""
        selectedIndex = 0
    }

    private func renderHUD(thumbnails: Bool) {
        let isStillActive = tapState.withLock { $0.isActive }
        guard isStillActive else { return }

        let visible = filteredWindows
        let clampedIndex = visible.isEmpty ? 0 : min(max(0, selectedIndex), visible.count - 1)
        selectedIndex = clampedIndex

        let view = WindowSwitcherHUDView(
            windows: visible,
            selectedIndex: clampedIndex,
            showThumbnails: thumbnails,
            searchQuery: searchQuery,
            onSelect: { [weak self] idx in
                self?.selectedIndex = idx
                self?.dismiss(commit: true)
            }
        )

        let headerHeight: CGFloat = searchQuery.isEmpty ? 0 : 38
        let footerHeight: CGFloat = 28
        let width: CGFloat
        let height: CGFloat
        if thumbnails {
            let count = max(1, min(visible.count, 5))
            width = min(920, max(420, CGFloat(count) * 184 + 24))
            height = 186 + headerHeight + footerHeight
        } else {
            width = 520
            let rowsHeight = max(60, min(420, CGFloat(max(1, visible.count)) * 44 + 16))
            height = rowsHeight + headerHeight + footerHeight
        }
        panelController.showCentered(content: view, size: NSSize(width: width, height: height))
    }

    // MARK: - Single-Window Focus (No .activateAllWindows)

    private func focusWindow(_ item: SwitchableWindow) {
        let now = CFAbsoluteTimeGetCurrent()
        appMRUTimestamps[item.pid] = now
        if let wid = item.windowID {
            windowMRUTimestamps[wid] = now
        }

        if let app = NSRunningApplication(processIdentifier: item.pid) {
            // Single-window focus: activate without bringing all windows forward.
            app.activate()
        }

        let axBox = SendableAXElement(element: item.axElement)
        let pid = item.pid
        let wasMinimized = item.isMinimized
        axQueue.async {
            let appEl = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appEl, 0.3)
            AXUIElementSetMessagingTimeout(axBox.element, 0.3)
            if wasMinimized {
                AXUIElementSetAttributeValue(axBox.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
            AXUIElementSetAttributeValue(axBox.element, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, axBox.element)
            AXUIElementPerformAction(axBox.element, kAXRaiseAction as CFString)
        }
    }

    // MARK: - True MRU Z-Order Enumeration

    private nonisolated static func collectWindowsInMRUOrder(
        apps: [(pid: pid_t, name: String)],
        currentSpaceOnly: Bool,
        showMinimized: Bool,
        appMRU: [pid_t: CFAbsoluteTime],
        windowMRU: [CGWindowID: CFAbsoluteTime]
    ) -> [RawWindowRecord] {
        // 1. Live on-screen Z-order from WindowServer (frontmost = rank 0).
        var zOrderByWindowID: [CGWindowID: Int] = [:]
        if let infoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] {
            var rank = 0
            for dict in infoList {
                let layer = (dict[kCGWindowLayer as String] as? Int) ?? -1
                guard layer == 0 else { continue }
                guard let num = dict[kCGWindowNumber as String] as? UInt32 else { continue }
                let wid = CGWindowID(num)
                if zOrderByWindowID[wid] == nil {
                    zOrderByWindowID[wid] = rank
                    rank += 1
                }
            }
        }

        var list: [RawWindowRecord] = []
        for app in apps {
            let appEl = AXUIElementCreateApplication(app.pid)
            AXUIElementSetMessagingTimeout(appEl, 0.22)

            var windowsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &windowsRef) == .success,
                  let axWindows = windowsRef as? [AXUIElement] else {
                continue
            }

            let appTimestamp = appMRU[app.pid] ?? 0

            for (index, winEl) in axWindows.enumerated() {
                AXUIElementSetMessagingTimeout(winEl, 0.18)

                var roleRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(winEl, kAXRoleAttribute as CFString, &roleRef) == .success,
                   let role = roleRef as? String, role != (kAXWindowRole as String) {
                    continue
                }

                var subroleRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(winEl, kAXSubroleAttribute as CFString, &subroleRef) == .success,
                   let subrole = subroleRef as? String,
                   subrole != (kAXStandardWindowSubrole as String) && subrole != (kAXDialogSubrole as String) {
                    continue
                }

                var minRef: CFTypeRef?
                let isMinimized: Bool = (AXUIElementCopyAttributeValue(winEl, kAXMinimizedAttribute as CFString, &minRef) == .success)
                    && ((minRef as? Bool) == true)

                if isMinimized && !showMinimized {
                    continue
                }

                var sizeRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(winEl, kAXSizeAttribute as CFString, &sizeRef) == .success,
                   let sv = sizeRef {
                    var sz = CGSize.zero
                    if AXValueGetValue(unsafeDowncast(sv, to: AXValue.self), .cgSize, &sz),
                       (sz.width < 60 || sz.height < 40) {
                        continue
                    }
                }

                var wid: CGWindowID = kCGNullWindowID
                let hasWid = RigAXGetWindowID(winEl, &wid)
                let resolvedWid: CGWindowID? = hasWid ? wid : nil
                let zRank = resolvedWid.flatMap { zOrderByWindowID[$0] }
                let isOnScreen = (zRank != nil) && !isMinimized

                if currentSpaceOnly && !isOnScreen {
                    continue
                }

                var titleRef: CFTypeRef?
                _ = AXUIElementCopyAttributeValue(winEl, kAXTitleAttribute as CFString, &titleRef)
                let trimmedTitle = (titleRef as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let resolvedTitle = (trimmedTitle?.isEmpty == false) ? trimmedTitle! : app.name

                let winTimestamp = resolvedWid.flatMap { windowMRU[$0] } ?? 0

                list.append(RawWindowRecord(
                    id: "\(app.pid)-\(hasWid ? Int(wid) : index)-\(index)",
                    windowID: resolvedWid,
                    pid: app.pid,
                    appName: app.name,
                    title: resolvedTitle,
                    isMinimized: isMinimized,
                    isOnScreen: isOnScreen,
                    zOrderRank: zRank ?? Int.max,
                    appMRUTimestamp: appTimestamp,
                    windowMRUTimestamp: winTimestamp,
                    axBox: SendableAXElement(element: winEl)
                ))
            }
        }

        return list.sorted { a, b in
            if a.isMinimized != b.isMinimized {
                return !a.isMinimized
            }
            if a.isOnScreen != b.isOnScreen {
                return a.isOnScreen
            }
            if a.isOnScreen && b.isOnScreen && a.zOrderRank != b.zOrderRank {
                return a.zOrderRank < b.zOrderRank
            }
            if a.windowMRUTimestamp != b.windowMRUTimestamp {
                return a.windowMRUTimestamp > b.windowMRUTimestamp
            }
            if a.appMRUTimestamp != b.appMRUTimestamp {
                return a.appMRUTimestamp > b.appMRUTimestamp
            }
            return a.appName.localizedCaseInsensitiveCompare(b.appName) == .orderedAscending
        }
    }

    // MARK: - Optional Live Thumbnails (ScreenCaptureKit, Strictly Gated)

    private func startThumbnailCapture(sessionID: UInt64) {
        guard config.liveThumbnails,
              moduleContext?.permissionCenter.screenRecordingGranted == true else {
            return
        }

        let targetIDs = allWindows.compactMap { $0.windowID }
        guard !targetIDs.isEmpty else { return }

        thumbnailTask?.cancel()
        thumbnailTask = Task { [weak self] in
            let captured = await Self.captureThumbnails(windowIDs: targetIDs)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                let stillActive = self.tapState.withLock { $0.isActive && $0.sessionID == sessionID }
                let now = CFAbsoluteTimeGetCurrent()
                for (wid, cgImage) in captured {
                    let nsImg = NSImage(cgImage: cgImage, size: NSSize(width: 160, height: 100))
                    self.thumbnailCache[wid] = CachedThumbnail(image: nsImg, capturedAt: now)
                }
                self.pruneThumbnailCache()

                guard stillActive else { return }
                for idx in self.allWindows.indices {
                    if let wid = self.allWindows[idx].windowID, let cached = self.thumbnailCache[wid] {
                        self.allWindows[idx].thumbnail = cached.image
                    }
                }
                self.renderHUD(thumbnails: true)
            }
        }
    }

    private func pruneThumbnailCache() {
        guard thumbnailCache.count > 48 else { return }
        let sortedKeys = thumbnailCache.sorted { $0.value.capturedAt < $1.value.capturedAt }.map(\.key)
        for key in sortedKeys.prefix(thumbnailCache.count - 40) {
            thumbnailCache.removeValue(forKey: key)
        }
    }

    private nonisolated static func captureThumbnails(windowIDs: [CGWindowID]) async -> [CGWindowID: CGImage] {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else {
            return [:]
        }
        let scMap = Dictionary(uniqueKeysWithValues: content.windows.map { ($0.windowID, $0) })
        var result: [CGWindowID: CGImage] = [:]
        for wid in windowIDs {
            if Task.isCancelled { break }
            guard let scWin = scMap[wid] else { continue }
            let filter = SCContentFilter(desktopIndependentWindow: scWin)
            let cfg = SCStreamConfiguration()
            cfg.width = 320
            cfg.height = 200
            cfg.showsCursor = false
            if let cgImg = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) {
                result[wid] = cgImg
            }
        }
        return result
    }

    // MARK: - Settings View

    public func makeSettingsView(context: ModuleContext) -> AnyView {
        AnyView(WindowSwitcherSettingsView(context: context))
    }
}

private struct WindowSwitcherHUDView: View {
    let windows: [SwitchableWindow]
    let selectedIndex: Int
    let showThumbnails: Bool
    let searchQuery: String
    let onSelect: (Int) -> Void

    private var selectedID: String? {
        windows.indices.contains(selectedIndex) ? windows[selectedIndex].id : nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if !searchQuery.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(searchQuery)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    Spacer()
                    Text("\(windows.count) match\(windows.count == 1 ? "" : "es")")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                Divider()
            }

            if windows.isEmpty {
                Text("No matching windows")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(20)
            } else if showThumbnails {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(Array(windows.enumerated()), id: \.element.id) { idx, win in
                                Button { onSelect(idx) } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        ZStack(alignment: .bottomTrailing) {
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .fill(Color.primary.opacity(0.08))
                                            if let thumb = win.thumbnail {
                                                Image(nsImage: thumb)
                                                    .resizable()
                                                    .aspectRatio(contentMode: .fill)
                                                    .clipped()
                                            } else if let icon = win.appIcon {
                                                Image(nsImage: icon)
                                                    .resizable()
                                                    .frame(width: 40, height: 40)
                                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                            }
                                            if win.isMinimized {
                                                Text("Min")
                                                    .font(.system(size: 9, weight: .semibold))
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 2)
                                                    .background(.ultraThinMaterial, in: Capsule())
                                                    .padding(5)
                                            }
                                        }
                                        .frame(width: 156, height: 96)
                                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                                        HStack(spacing: 5) {
                                            if let icon = win.appIcon {
                                                Image(nsImage: icon)
                                                    .resizable()
                                                    .frame(width: 14, height: 14)
                                            }
                                            Text(win.appName)
                                                .font(.caption.weight(.medium))
                                                .lineLimit(1)
                                        }
                                        Text(win.title)
                                            .font(.caption2)
                                            .foregroundStyle(idx == selectedIndex ? Color.white.opacity(0.85) : .secondary)
                                            .lineLimit(1)
                                    }
                                    .padding(8)
                                    .frame(width: 172)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(idx == selectedIndex ? Color.accentColor : Color.clear)
                                    )
                                    .foregroundStyle(idx == selectedIndex ? Color.white : Color.primary)
                                }
                                .buttonStyle(.plain)
                                .id(win.id)
                            }
                        }
                        .padding(10)
                    }
                    .onAppear {
                        if let id = selectedID {
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
                    .onChange(of: selectedID) { _, newID in
                        if let newID {
                            proxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(Array(windows.enumerated()), id: \.element.id) { idx, win in
                                Button { onSelect(idx) } label: {
                                    HStack(spacing: 10) {
                                        if let icon = win.appIcon {
                                            Image(nsImage: icon)
                                                .resizable()
                                                .frame(width: 22, height: 22)
                                                .opacity(win.isMinimized ? 0.55 : 1.0)
                                        }
                                        Text(win.title)
                                            .font(.body)
                                            .lineLimit(1)
                                        if win.isMinimized {
                                            Text("Minimized")
                                                .font(.caption2)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(
                                                    (idx == selectedIndex ? Color.white.opacity(0.2) : Color.secondary.opacity(0.15)),
                                                    in: Capsule()
                                                )
                                        }
                                        Spacer(minLength: 8)
                                        Text(win.appName)
                                            .font(.caption)
                                            .foregroundStyle(idx == selectedIndex ? Color.white.opacity(0.85) : .secondary)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(idx == selectedIndex ? Color.accentColor : Color.clear)
                                    )
                                    .foregroundStyle(idx == selectedIndex ? Color.white : Color.primary)
                                }
                                .buttonStyle(.plain)
                                .id(win.id)
                            }
                        }
                        .padding(8)
                    }
                    .onAppear {
                        if let id = selectedID {
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
                    .onChange(of: selectedID) { _, newID in
                        if let newID {
                            proxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
            }

            Divider()
            HStack(spacing: 12) {
                Text("↩ Switch")
                Text("W Close")
                Text("M Minimize")
                Text("Q Quit")
                Spacer()
                Text("Type to filter • Esc Cancel")
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .frame(height: 27)
        }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.7), lineWidth: 0.5)
        )
    }
}

private struct WindowSwitcherSettingsView: View {
    let context: ModuleContext

    private var config: WindowSwitcherConfig {
        context.configStore.decodeModuleConfig(
            WindowSwitcherConfig.self,
            moduleID: RigModuleID.windowSwitcher,
            default: .defaultValue
        )
    }

    private func updateConfig(_ mutate: (inout WindowSwitcherConfig) -> Void) {
        var copy = config
        mutate(&copy)
        context.configStore.encodeModuleConfig(copy, moduleID: RigModuleID.windowSwitcher)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupedSection("Shortcut") {
                SettingsRow("Switch Windows", subtitle: "Hold modifier to browse; add Shift to cycle backward.") {
                    KeycapRecorder(
                        spec: Binding(
                            get: { context.configStore.hotkey(for: WindowSwitcherModule.cycleActionID) },
                            set: { context.hotkeyRegistry.updateShortcut($0, for: WindowSwitcherModule.cycleActionID) }
                        ),
                        host: context.host,
                        conflictText: context.hotkeyRegistry.conflictDescription(for: WindowSwitcherModule.cycleActionID)
                    )
                }
            }

            GroupedSection("Window Filtering") {
                SettingsRow(
                    "Current Space only",
                    subtitle: "Limit the switcher to windows visible on the active Space."
                ) {
                    Toggle("", isOn: Binding(
                        get: { config.currentSpaceOnly },
                        set: { enabled in updateConfig { $0.currentSpaceOnly = enabled } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                InsetDivider()
                SettingsRow(
                    "Show minimized windows",
                    subtitle: "Include minimized windows at the end of the list and unminimize on focus."
                ) {
                    Toggle("", isOn: Binding(
                        get: { config.showMinimized },
                        set: { enabled in updateConfig { $0.showMinimized = enabled } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }

            GroupedSection("Previews") {
                SettingsRow(
                    "Live window thumbnails",
                    subtitle: "Uses Screen Recording (optional) to render live window previews."
                ) {
                    Toggle("", isOn: Binding(
                        get: { config.liveThumbnails },
                        set: { enabled in
                            updateConfig { $0.liveThumbnails = enabled }
                            if enabled && !context.permissionCenter.screenRecordingGranted {
                                context.permissionCenter.request(.screenRecording)
                            }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                if config.liveThumbnails && !context.permissionCenter.screenRecordingGranted {
                    InsetDivider()
                    SettingsRow("Screen Recording is required for live thumbnails") {
                        HStack(spacing: 8) {
                            Button("Grant Permission") {
                                context.permissionCenter.request(.screenRecording)
                            }
                            Button("Relaunch Rig") {
                                context.permissionCenter.relaunchApplication()
                            }
                        }
                    }
                }
            }
        }
    }
}
