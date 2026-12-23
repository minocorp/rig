import AppKit
@preconcurrency import ApplicationServices
import Carbon.HIToolbox
import CoreKit
import CoreUI
import os
@preconcurrency import ScreenCaptureKit
import SwiftUI

struct SwitchableWindow: Identifiable {
    let id: String
    let windowID: CGWindowID?
    let pid: pid_t
    let appName: String
    let title: String
    let isMinimized: Bool
    let appIcon: NSImage?
    let ref: AXRef
    var thumbnail: NSImage?
}

struct WindowSwitcherConfig: ModuleConfig {
    var currentSpaceOnly = false
    var showMinimized = true
    var liveThumbnails = false

    init() {}

    init(currentSpaceOnly: Bool, showMinimized: Bool, liveThumbnails: Bool) {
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

private struct CachedThumbnail {
    let image: NSImage
    let capturedAt: CFAbsoluteTime
}

@MainActor
public final class WindowSwitcherModule: UtilityModule {
    public static let cycleActionID = "windowSwitcher.cycle"

    public static let descriptor = ModuleDescriptor(
        id: RigModuleID.windowSwitcher,
        name: "Window Switcher",
        summary: "Switch between windows and find them by name",
        symbolName: "rectangle.stack",
        requiredPermissions: [.accessibility],
        optionalPermissions: [.screenRecording],
        inputLanes: [.keyboard]
    )

    public var defaultHotkeys: [String: HotkeySpec] {
        [Self.cycleActionID: SwitcherKeyMachine.defaultCycleSpec]
    }

    public var hotkeyDescriptors: [HotkeyDescriptor] {
        [
            HotkeyDescriptor(
                id: Self.cycleActionID,
                moduleID: id,
                moduleName: name,
                actionTitle: "Switch windows",
                usesCarbonEngine: false
            )
        ]
    }

    private static let thumbnailMaxAge: CFAbsoluteTime = 15
    private static let thumbnailCacheLimit = 48
    private static let thumbnailCacheKeep = 40

    private let panelController = FloatingPanelController<WindowSwitcherHUDView>()
    /// The key handler's state. The handler runs on the keyboard lane thread and only
    /// locks, decides and queues a command (§4).
    private let keyState = OSAllocatedUnfairLock(initialState: SwitcherKeyMachine())

    private var runtime: ModuleRuntime?
    private var config = WindowSwitcherConfig()
    private var allWindows: [SwitchableWindow] = []
    private var selectedIndex = 0
    private var searchQuery = ""
    private var activeSessionID: UInt64 = 0
    private var showsThumbnails = false
    private var thumbnailTask: RuntimeHandle?
    private var thumbnailCache: [CGWindowID: CachedThumbnail] = [:]
    /// Icons of apps that had windows in the switcher, by pid (W5).
    private var iconCache: [pid_t: NSImage] = [:]
    private var history = SwitcherHistory()

    public init() {}

    public func start(_ rt: ModuleRuntime) async throws {
        runtime = rt
        config = rt.config.load(WindowSwitcherConfig.self)
        // A session left over from the previous run must not swallow keys in this one.
        _ = keyState.withLock { $0.laneDidReset() }
        if let front = NSWorkspace.shared.frontmostApplication {
            history.appActivated(front.processIdentifier, at: CFAbsoluteTimeGetCurrent())
        }

        rt.observe(.workspace, NSWorkspace.didActivateApplicationNotification, "appActivated") { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.history.appActivated(app.processIdentifier, at: CFAbsoluteTimeGetCurrent())
        }
        rt.observe(.workspace, NSWorkspace.didTerminateApplicationNotification, "appTerminated") { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.history.appTerminated(app.processIdentifier)
            self?.iconCache.removeValue(forKey: app.processIdentifier)
        }
        rt.every(.seconds(120), "pruneHistory") { [weak self] in
            self?.pruneHistory()
        }

        let keyState = self.keyState
        rt.hotkeys.observeTapShortcut(Self.cycleActionID) { spec in
            keyState.withLock { $0.cycleSpec = spec }
        }

        // Commands reach the main actor in the order the key handler sent them.
        let (commands, sink) = AsyncStream.makeStream(of: SwitcherCommand.self, bufferingPolicy: .bufferingOldest(512))
        rt.task("commands") { [weak self] in
            for await command in commands {
                guard rt.isOpen, let self else { return }
                // Attributes a main-thread hang here to this module (§10.3).
                ActivityTracker.main.run(moduleID: rt.id, label: "switcher.command") {
                    self.apply(command)
                }
            }
        }

        rt.input.key("cycle", priority: 20, onReset: { _ in
            // The lane was reset and key-ups may be lost: never keep swallowing keys (W3).
            if let session = keyState.withLock({ $0.laneDidReset() }) {
                sink.yield(.cancel(sessionID: session))
            }
        }) { type, keyCode, flags, _ in
            let output = keyState.withLock { state in
                state.handle(type: type, keyCode: keyCode, flags: flags) { code in
                    // The cached layout, never TIS, on the lane thread (W2).
                    KeyboardLayoutCache.shared.character(for: code)
                }
            }
            if let command = output.command {
                sink.yield(command)
            }
            return output.decision
        }
    }

    public func willStop(_ rt: ModuleRuntime) async {
        _ = keyState.withLock { $0.laneDidReset() }
        closePanel()
        runtime = nil
    }

    public func configDidChange(_ rt: ModuleRuntime) async {
        config = rt.config.load(WindowSwitcherConfig.self)
    }

    public func makeSettingsView(_ context: ModuleSettingsContext) -> AnyView {
        AnyView(WindowSwitcherSettingsView(context: context))
    }

    // MARK: Commands

    private func apply(_ command: SwitcherCommand) {
        switch command {
        case .begin(let sessionID, let reverse):
            beginCycle(sessionID: sessionID, reverse: reverse)
        case .step(let reverse):
            stepSelection(reverse: reverse)
        case .commit(let sessionID):
            commitFromRelease(sessionID: sessionID)
        case .cancel(let sessionID):
            keyState.withLock { $0.didDismiss(session: sessionID) }
            closePanel()
        case .clearSearch:
            setSearchQuery("")
        case .appendSearch(let character):
            setSearchQuery(searchQuery + character)
        case .backspace:
            guard !searchQuery.isEmpty else { return }
            setSearchQuery(String(searchQuery.dropLast()))
        case .closeSelected:
            closeSelectedWindow()
        case .quitSelected:
            quitSelectedApp()
        case .toggleMinimizeSelected:
            toggleMinimizeSelectedWindow()
        }
    }

    private var filteredWindows: [SwitchableWindow] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return allWindows }
        return allWindows.filter { win in
            win.title.lowercased().contains(q) || win.appName.lowercased().contains(q)
        }
    }

    private func beginCycle(sessionID: UInt64, reverse: Bool) {
        guard let rt = runtime, rt.isOpen else { return }
        activeSessionID = sessionID
        searchQuery = ""
        selectedIndex = 0
        allWindows = []
        cancelThumbnails()

        let options = SwitcherCollectOptions(
            currentSpaceOnly: config.currentSpaceOnly,
            showMinimized: config.showMinimized,
            wantThumbnails: config.liveThumbnails
        )
        let apps = switchableApps()
        let lastFocused = history.windowLastFocused

        rt.task("collectWindows") { [weak self] in
            let collection = await rt.ax.perform(deadline: SwitcherWindowCollector.deadline) { session in
                SwitcherWindowCollector.collect(
                    session: session,
                    apps: apps,
                    options: options,
                    windowLastFocused: lastFocused
                )
            }
            guard rt.isOpen, let self else { return }
            ActivityTracker.main.run(moduleID: rt.id, label: "switcher.showWindows") {
                self.finishCollection(collection, sessionID: sessionID, reverse: reverse)
            }
        }
    }

    /// Regular apps other than Rig. `RunningApps` skips pid -1 and duplicate pids (W1).
    private func switchableApps() -> [SwitcherApp] {
        let ownPID = getpid()
        let ownBundleID = Bundle.main.bundleIdentifier
        let lastActivated = history.appLastActivated
        return RunningApps.map { app -> SwitcherApp? in
            guard app.activationPolicy == .regular,
                  !app.isTerminated,
                  app.processIdentifier != ownPID,
                  app.bundleIdentifier != ownBundleID else {
                return nil
            }
            return SwitcherApp(
                pid: app.processIdentifier,
                name: app.localizedName ?? String(localized: "App"),
                lastActivated: lastActivated[app.processIdentifier] ?? 0
            )
        }
        .values
        .sorted { $0.pid < $1.pid }
    }

    private func finishCollection(_ collection: SwitcherCollection, sessionID: UInt64, reverse: Bool) {
        if collection.hitDeadline || collection.failedApps > 0 {
            runtime?.log.info("window list: \(collection.failedApps) app(s) did not answer, \(collection.skippedApps) skipped at the deadline")
        }
        guard let state = keyState.withLock({ $0.collectionDidLoad(session: sessionID) }) else { return }

        let wantThumbnails = collection.screenCaptureAllowed
        let now = CFAbsoluteTimeGetCurrent()
        let windows: [SwitchableWindow] = collection.windows.map { item in
            var thumbnail: NSImage?
            if wantThumbnails, let id = item.windowID, let cached = thumbnailCache[id],
               now - cached.capturedAt < Self.thumbnailMaxAge {
                thumbnail = cached.image
            }
            return SwitchableWindow(
                id: item.id,
                windowID: item.windowID,
                pid: item.pid,
                appName: item.appName,
                title: item.title,
                isMinimized: item.isMinimized,
                appIcon: icon(for: item.pid),
                ref: item.ref,
                thumbnail: thumbnail
            )
        }

        guard !windows.isEmpty else {
            keyState.withLock { $0.collectionWasEmpty(session: sessionID) }
            return
        }

        let steps = state.pendingSteps != 0 ? state.pendingSteps : (reverse ? -1 : 1)
        let index = SwitcherWindowCollector.selectionIndex(steps: steps, count: windows.count)

        guard state.isActive else {
            // Released (or Return) before the windows arrived: focus without showing.
            if keyState.withLock({ $0.consumePendingCommit(session: sessionID) }) {
                focusWindow(windows[index])
            }
            return
        }

        allWindows = windows
        selectedIndex = index
        showsThumbnails = wantThumbnails
        renderHUD()
        if wantThumbnails {
            startThumbnailCapture(sessionID: sessionID)
        }
    }

    /// Only apps with windows in the list, cached until the app quits (W5).
    private func icon(for pid: pid_t) -> NSImage? {
        if let cached = iconCache[pid] {
            return cached
        }
        guard let icon = NSRunningApplication(processIdentifier: pid)?.icon else { return nil }
        iconCache[pid] = icon
        return icon
    }

    private func commitFromRelease(sessionID: UInt64) {
        let loaded = keyState.withLock { $0.isLoaded(session: sessionID) }
        guard loaded, activeSessionID == sessionID else { return }
        dismiss(commit: true)
    }

    private func stepSelection(reverse: Bool) {
        let visible = filteredWindows
        guard !visible.isEmpty else { return }
        let delta = reverse ? -1 : 1
        selectedIndex = (selectedIndex + delta + visible.count) % visible.count
        renderHUD()
    }

    private func setSearchQuery(_ query: String) {
        searchQuery = query
        let hasQuery = !query.isEmpty
        keyState.withLock { $0.hasSearchQuery = hasQuery }
        selectedIndex = 0
        renderHUD()
    }

    private var selectedWindow: SwitchableWindow? {
        let visible = filteredWindows
        return visible.indices.contains(selectedIndex) ? visible[selectedIndex] : nil
    }

    private func closeSelectedWindow() {
        guard let target = selectedWindow else { return }
        let ref = target.ref
        axTask("closeWindow") { session in
            if case .value(let button) = session.element(ref, kAXCloseButtonAttribute) {
                session.perform(button, kAXPressAction)
            }
        }
        allWindows.removeAll { $0.id == target.id }
        adjustSelectionAfterMutation()
    }

    private func quitSelectedApp() {
        guard let target = selectedWindow else { return }
        if let app = NSRunningApplication(processIdentifier: target.pid) {
            _ = app.terminate()
        }
        allWindows.removeAll { $0.pid == target.pid }
        adjustSelectionAfterMutation()
    }

    private func toggleMinimizeSelectedWindow() {
        guard let target = selectedWindow else { return }
        let minimize = !target.isMinimized
        let ref = target.ref
        axTask("minimizeWindow") { session in
            let value: CFBoolean = minimize ? kCFBooleanTrue : kCFBooleanFalse
            session.set(ref, kAXMinimizedAttribute, value)
        }

        if minimize && !config.showMinimized {
            allWindows.removeAll { $0.id == target.id }
        } else if let idx = allWindows.firstIndex(where: { $0.id == target.id }) {
            let old = allWindows[idx]
            allWindows[idx] = SwitchableWindow(
                id: old.id,
                windowID: old.windowID,
                pid: old.pid,
                appName: old.appName,
                title: old.title,
                isMinimized: minimize,
                appIcon: old.appIcon,
                ref: old.ref,
                thumbnail: old.thumbnail
            )
        }
        adjustSelectionAfterMutation()
    }

    private func adjustSelectionAfterMutation() {
        if allWindows.isEmpty {
            dismiss(commit: false)
            return
        }
        let visible = filteredWindows
        selectedIndex = visible.isEmpty ? 0 : min(selectedIndex, visible.count - 1)
        renderHUD()
    }

    private func dismiss(commit: Bool) {
        let chosen = commit ? selectedWindow : nil
        let session = activeSessionID
        keyState.withLock { $0.didDismiss(session: session) }
        closePanel()
        if let chosen {
            focusWindow(chosen)
        }
    }

    private func closePanel() {
        cancelThumbnails()
        panelController.hide()
        allWindows.removeAll()
        searchQuery = ""
        selectedIndex = 0
    }

    private func renderHUD() {
        let session = activeSessionID
        let isStillActive = keyState.withLock { $0.isActive && $0.sessionID == session }
        guard isStillActive else { return }

        let visible = filteredWindows
        let clampedIndex = visible.isEmpty ? 0 : min(max(0, selectedIndex), visible.count - 1)
        selectedIndex = clampedIndex
        let thumbnails = showsThumbnails

        let view = WindowSwitcherHUDView(
            windows: visible,
            selectedIndex: clampedIndex,
            showThumbnails: thumbnails,
            searchQuery: searchQuery,
            actionModifier: SwitcherKeyMachine.actionModifierSymbol(for: keyState.withLock { $0.cycleSpec }),
            onSelect: { [weak self] idx in
                self?.selectedIndex = idx
                self?.dismiss(commit: true)
            }
        )

        let headerHeight: CGFloat = 38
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

    private func focusWindow(_ item: SwitchableWindow) {
        let now = CFAbsoluteTimeGetCurrent()
        history.appActivated(item.pid, at: now)
        history.windowFocused(item.windowID, at: now)

        NSRunningApplication(processIdentifier: item.pid)?.activate()

        let ref = item.ref
        let pid = item.pid
        let wasMinimized = item.isMinimized
        axTask("focusWindow") { session in
            if wasMinimized {
                session.set(ref, kAXMinimizedAttribute, kCFBooleanFalse)
            }
            session.set(ref, kAXMainAttribute, kCFBooleanTrue)
            session.set(session.application(pid), kAXFocusedWindowAttribute, ref.element)
            session.perform(ref, kAXRaiseAction)
        }
    }

    /// Fire-and-forget AX work on the module's AX queue.
    private func axTask(_ label: StaticString, _ body: @escaping @Sendable (AXSession) -> Void) {
        guard let rt = runtime, rt.isOpen else { return }
        rt.task(label) {
            await rt.ax.perform(body)
        }
    }

    // MARK: Housekeeping

    /// Drops history, icons and thumbnails of apps and windows that are gone (W7).
    private func pruneHistory() {
        guard let rt = runtime, rt.isOpen else { return }
        rt.task("pruneHistory") { [weak self] in
            let live = try? await rt.blocking("liveWindowIDs", coalesce: true) {
                SwitcherWindowCollector.liveWindowIDs()
            }
            guard rt.isOpen, let self else { return }
            let livePIDs = Set(RunningApps.byPID().keys)
            self.history.prune(liveWindowIDs: live, livePIDs: livePIDs)
            self.iconCache = self.iconCache.filter { livePIDs.contains($0.key) }
            if let live {
                self.thumbnailCache = self.thumbnailCache.filter { live.contains($0.key) }
            }
        }
    }

    // MARK: Thumbnails

    private func cancelThumbnails() {
        thumbnailTask?.cancel()
        thumbnailTask = nil
    }

    private func startThumbnailCapture(sessionID: UInt64) {
        guard let rt = runtime, rt.isOpen else { return }
        let targetIDs = allWindows.compactMap(\.windowID)
        guard !targetIDs.isEmpty else { return }

        cancelThumbnails()
        thumbnailTask = rt.task("thumbnails") { [weak self] in
            let captured = await Self.captureThumbnails(windowIDs: targetIDs)
            guard !Task.isCancelled, let self else { return }
            self.applyThumbnails(captured, sessionID: sessionID)
        }
    }

    private func applyThumbnails(_ captured: [CGWindowID: CGImage], sessionID: UInt64) {
        let now = CFAbsoluteTimeGetCurrent()
        for (id, image) in captured {
            thumbnailCache[id] = CachedThumbnail(
                image: NSImage(cgImage: image, size: NSSize(width: 160, height: 100)),
                capturedAt: now
            )
        }
        pruneThumbnailCache()

        let stillActive = keyState.withLock { $0.isActive && $0.sessionID == sessionID }
        guard stillActive else { return }
        for idx in allWindows.indices {
            if let id = allWindows[idx].windowID, let cached = thumbnailCache[id] {
                allWindows[idx].thumbnail = cached.image
            }
        }
        renderHUD()
    }

    private func pruneThumbnailCache() {
        guard thumbnailCache.count > Self.thumbnailCacheLimit else { return }
        let oldest = thumbnailCache.sorted { $0.value.capturedAt < $1.value.capturedAt }.map(\.key)
        for key in oldest.prefix(thumbnailCache.count - Self.thumbnailCacheKeep) {
            thumbnailCache.removeValue(forKey: key)
        }
    }

    private nonisolated static func captureThumbnails(windowIDs: [CGWindowID]) async -> [CGWindowID: CGImage] {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else {
            return [:]
        }
        let scMap = Dictionary(firstWins: content.windows.map { ($0.windowID, $0) })
        var result: [CGWindowID: CGImage] = [:]
        for wid in windowIDs {
            if Task.isCancelled { break }
            guard let scWin = scMap[wid] else { continue }
            let filter = SCContentFilter(desktopIndependentWindow: scWin)
            let cfg = SCStreamConfiguration()
            cfg.width = 320
            cfg.height = 200
            cfg.showsCursor = false
            if let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) {
                result[wid] = image
            }
        }
        return result
    }
}
