import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import CoreKit
import CoreUI
import Observation
import PlatformCBridge
import SwiftUI

@MainActor
@Observable
public final class MenuBarState {
    public var isCollapsed: Bool = false
    public var isDividerPositionedCorrectly: Bool = true
    public var isSearchBarOpen: Bool = false
    public var hidingMethod: MenuBarHidingMethod = .statusItemLength
    /// The item list and, on macOS 27 and later, hiding need Accessibility for every app.
    public var needsAccessibility: Bool = false
    public var isScanning: Bool = false
    public var items: [MenuBarExtraItem] = []
    public var searchQuery: String = ""
    public var selectedIndex: Int = 0

    public var filteredItems: [MenuBarExtraItem] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return items }
        return items.filter { item in
            item.ownerName.localizedCaseInsensitiveContains(q)
                || item.title.localizedCaseInsensitiveContains(q)
                || (item.bundleIdentifier?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }
}

@MainActor
public final class MenuBarManagerModule: UtilityModule {
    public static let toggleActionID = "menuBar.toggle"
    public static let searchActionID = "menuBar.search"

    public static let descriptor = ModuleDescriptor(
        id: RigModuleID.menuBar,
        name: "Menu Bar",
        symbolName: "menubar.rectangle",
        optionalPermissions: [.accessibility],
        supportsControlCenter: true
    )

    public var defaultHotkeys: [String: HotkeySpec] {
        [
            Self.toggleActionID: HotkeySpec(keyCode: UInt32(kVK_ANSI_B), modifiers: ["control", "option"]),
            Self.searchActionID: HotkeySpec(keyCode: UInt32(kVK_ANSI_B), modifiers: ["control", "option", "shift"])
        ]
    }

    public var hotkeyDescriptors: [HotkeyDescriptor] {
        [
            HotkeyDescriptor(
                id: Self.toggleActionID,
                moduleID: RigModuleID.menuBar,
                moduleName: name,
                actionTitle: "Hide or show icons",
                usesCarbonEngine: true
            ),
            HotkeyDescriptor(
                id: Self.searchActionID,
                moduleID: RigModuleID.menuBar,
                moduleName: name,
                actionTitle: "Search menu bar",
                usesCarbonEngine: true
            )
        ]
    }

    public let state = MenuBarState()

    private weak var context: ModuleContext?
    private var toggleItem: NSStatusItem?
    private var dividerItem: NSStatusItem?
    private var autoCollapseSeconds: Double = 10
    private var hoverRevealEnabled: Bool = false
    private var scrollRevealEnabled: Bool = false
    private var persistedCollapsed: Bool = false

    private var autoCollapseTimer: Timer?
    private var startupRestoreTask: Task<Void, Never>?
    private var hoverDwellTask: Task<Void, Never>?
    private var lastScrollTriggerDate: Date = .distantPast

    private var globalPointerMonitor: Any?
    private var localPointerMonitor: Any?

    private let searchPanelController = FloatingPanelController<MenuBarSearchBarView>()
    private var isPersistingCollapseChange = false

    private let hidingMethod = MenuBarHidingMethod.current
    private var scanTask: Task<Void, Never>?
    /// macOS 27+: the MenuBarClientCore assertion that keeps only `visibleApps` while collapsed.
    private var visibilityAssertion: AnyObject?
    private var visibilityRequest = 0
    private var visibleApps: Set<String> = []
    /// macOS 27+: while the restriction holds, MenuBarAgent ignores clicks on the clock, so
    /// Notification Center can't open from it (Hidden Bar #410). A click on the clock while
    /// collapsed expands the bar instead, and the next click opens Notification Center.
    private var clockItem: MenuBarExtraItem?
    private var clockClickMonitor: Any?
    /// macOS 27+: hiding also hides the capsule naming an app that records, so a recording
    /// that starts while icons are hidden shows them again.
    private var captureMonitor: CaptureActivityMonitor?

    private static let collapsedDividerLength: CGFloat = 10_000
    private static let expandedDividerLength: CGFloat = 16

    public init() {
        searchPanelController.onDismiss = { [weak self] in
            self?.state.isSearchBarOpen = false
            self?.scheduleAutoCollapseIfNeeded()
        }
    }

    public func start(_ rt: ModuleRuntime) async throws {
        let context = rt.context
        self.context = context
        loadSettings(from: context.configStore)
        state.hidingMethod = hidingMethod

        let toggle = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        toggle.autosaveName = "ai.minocorp.rig.menubar.toggle"
        if let button = toggle.button {
            button.target = self
            button.action = #selector(toggleStatusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "Hide or show icons"
        }
        self.toggleItem = toggle

        let divider = NSStatusBar.system.statusItem(withLength: Self.expandedDividerLength)
        divider.autosaveName = "ai.minocorp.rig.menubar.divider"
        if let button = divider.button {
            button.title = "│"
            button.font = NSFont.menuBarFont(ofSize: 0)
            button.isEnabled = false
            button.toolTip = "Drag icons left of here to hide them"
        }
        self.dividerItem = divider

        // macOS 27 removes a divider that an earlier Rig stretched past the screen, and the
        // autosaved visibility would keep it removed. Both items must be in the bar.
        toggle.isVisible = true
        divider.isVisible = true

        if hidingMethod == .appVisibility {
            let monitor = CaptureActivityMonitor()
            monitor.onStart = { [weak self] in self?.captureDidStart() }
            monitor.start()
            captureMonitor = monitor
        }

        updateToggleChevron(collapsed: false)

        context.hotkeyRegistry.bindCarbonAction(id: Self.toggleActionID) { [weak self] in
            guard let self else { return }
            self.setCollapsed(!self.state.isCollapsed, scheduleAutoCollapse: true, interactive: true)
        }
        context.hotkeyRegistry.bindCarbonAction(id: Self.searchActionID) { [weak self] in
            self?.toggleSearchBar()
        }

        reconfigurePointerMonitors()

        let desiredCollapsed = persistedCollapsed
        startupRestoreTask?.cancel()
        startupRestoreTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled, let self else { return }
            self.recheckDividerOrder()
            if desiredCollapsed {
                self.setCollapsed(true, scheduleAutoCollapse: false, interactive: false, persist: false)
            } else {
                self.setCollapsed(false, scheduleAutoCollapse: false, interactive: false, persist: false)
            }
        }
    }

    public func willStop(_ rt: ModuleRuntime) async {
        startupRestoreTask?.cancel()
        startupRestoreTask = nil
        hoverDwellTask?.cancel()
        hoverDwellTask = nil
        autoCollapseTimer?.invalidate()
        autoCollapseTimer = nil
        removePointerMonitors()
        scanTask?.cancel()
        scanTask = nil
        captureMonitor?.stop()
        captureMonitor = nil
        releaseAppVisibility()
        searchPanelController.hide()
        state.isSearchBarOpen = false
        state.isCollapsed = false

        context?.hotkeyRegistry.unbindCarbonAction(id: Self.toggleActionID)
        context?.hotkeyRegistry.unbindCarbonAction(id: Self.searchActionID)

        if let dividerItem {
            NSStatusBar.system.removeStatusItem(dividerItem)
            self.dividerItem = nil
        }
        if let toggleItem {
            NSStatusBar.system.removeStatusItem(toggleItem)
            self.toggleItem = nil
        }
    }

    public func configDidChange(_ rt: ModuleRuntime) async {
        let context = rt.context
        self.context = context
        let previousAutoCollapse = autoCollapseSeconds
        let previousHover = hoverRevealEnabled
        let previousScroll = scrollRevealEnabled

        loadSettings(from: context.configStore)

        if previousHover != hoverRevealEnabled || previousScroll != scrollRevealEnabled {
            reconfigurePointerMonitors()
        }

        if previousAutoCollapse != autoCollapseSeconds {
            autoCollapseTimer?.invalidate()
            autoCollapseTimer = nil
            if !state.isCollapsed && !state.isSearchBarOpen && autoCollapseSeconds > 0 {
                scheduleAutoCollapseIfNeeded()
            }
        }
    }

    private func loadSettings(from store: ConfigStore) {
        autoCollapseSeconds = store.moduleValue(moduleID: id, key: "autoCollapseSeconds")?.doubleValue ?? 10
        hoverRevealEnabled = store.moduleValue(moduleID: id, key: "hoverReveal")?.boolValue ?? false
        scrollRevealEnabled = store.moduleValue(moduleID: id, key: "scrollReveal")?.boolValue ?? false
        persistedCollapsed = store.moduleValue(moduleID: id, key: "isCollapsed")?.boolValue ?? false
        visibleApps = Set(store.moduleValue(moduleID: id, key: "visibleApps")?.stringArrayValue ?? [])
    }

    @objc private func toggleStatusItemClicked(_ sender: Any?) {
        if let event = NSApp.currentEvent,
           event.type == .rightMouseUp || event.modifierFlags.contains(.option) {
            toggleSearchBar()
            return
        }
        setCollapsed(!state.isCollapsed, scheduleAutoCollapse: true, interactive: true)
    }

    @discardableResult
    public func recheckDividerOrder() -> Bool {
        guard let toggleWindow = toggleItem?.button?.window,
              let dividerWindow = dividerItem?.button?.window else {
            return state.isDividerPositionedCorrectly
        }

        let toggleFrame = toggleWindow.frame
        let dividerFrame = dividerWindow.frame

        guard toggleFrame.width > 0, dividerFrame.width > 0 else {
            return true
        }

        let isValid = dividerFrame.minX < toggleFrame.minX
        state.isDividerPositionedCorrectly = isValid
        return isValid
    }

    public func setCollapsed(
        _ collapsed: Bool,
        scheduleAutoCollapse: Bool = true,
        interactive: Bool = false,
        persist: Bool = true
    ) {
        autoCollapseTimer?.invalidate()
        autoCollapseTimer = nil

        if collapsed {
            if !recheckDividerOrder() {
                state.isCollapsed = false
                if hidingMethod == .statusItemLength {
                    dividerItem?.length = Self.expandedDividerLength
                }
                updateToggleChevron(collapsed: false)
                if interactive {
                    HUDController.shared.show(
                        symbol: "exclamationmark.triangle.fill",
                        title: "Move the divider left",
                        duration: 2.2
                    )
                }
                return
            }
            switch hidingMethod {
            case .statusItemLength:
                break
            case .appVisibility:
                // Rig reads where each app's icons sit to know which apps to keep.
                guard MenuBarAccessibility.canReadAllApps() else {
                    state.needsAccessibility = true
                    if interactive {
                        HUDController.shared.show(
                            symbol: "hand.raised.fill",
                            title: "Allow Accessibility",
                            subtitle: "Rig needs it for all apps to hide icons",
                            duration: 2.2
                        )
                    }
                    return
                }
            case .needsApplicationsFolder:
                if interactive {
                    HUDController.shared.show(
                        symbol: "folder.fill",
                        title: "Move Rig to Applications",
                        subtitle: "macOS hides icons only for apps there",
                        duration: 2.6
                    )
                }
                return
            case .unavailable:
                if interactive {
                    HUDController.shared.show(
                        symbol: "menubar.rectangle",
                        title: "Can't hide icons",
                        subtitle: "This version of macOS doesn't allow it",
                        duration: 2.2
                    )
                }
                return
            }
        }

        state.isCollapsed = collapsed
        switch hidingMethod {
        case .statusItemLength:
            dividerItem?.length = collapsed ? Self.collapsedDividerLength : Self.expandedDividerLength
        case .appVisibility:
            if collapsed {
                applyAppVisibility(interactive: interactive)
            } else {
                releaseAppVisibility()
            }
        case .needsApplicationsFolder, .unavailable:
            break
        }
        updateToggleChevron(collapsed: collapsed)

        if persist && !isPersistingCollapseChange, let store = context?.configStore {
            isPersistingCollapseChange = true
            persistedCollapsed = collapsed
            store.setModuleValue(moduleID: id, key: "isCollapsed", value: .bool(collapsed))
            isPersistingCollapseChange = false
        }

        if !collapsed && scheduleAutoCollapse && !state.isSearchBarOpen {
            scheduleAutoCollapseIfNeeded()
        }
    }

    /// macOS 27+: keeps the apps right of the divider and hides the rest. The divider
    /// never grows here, because MenuBarAgent removes a status item wider than the screen.
    private func applyAppVisibility(interactive: Bool) {
        visibilityRequest += 1
        let request = visibilityRequest
        let apps = MenuBarAccessibility.runningApps(excluding: ProcessInfo.processInfo.processIdentifier)
        let dividerMidX = dividerItem?.button?.window?.frame.midX
        let previous = visibleApps
        let ownBundleIdentifier = Bundle.main.bundleIdentifier

        Task { @MainActor [weak self] in
            let items = await Task.detached(priority: .userInitiated) {
                MenuBarAccessibility.scan(apps)
            }.value
            guard let self, request == self.visibilityRequest, self.state.isCollapsed else { return }
            guard let dividerMidX else {
                self.failAppVisibility(message: "Rig couldn't find its divider", interactive: interactive)
                return
            }

            self.clockItem = items.first(where: \.isClock)
            let visible = MenuBarVisibilityPlan.visibleApps(
                items: items,
                dividerMidX: dividerMidX,
                previouslyVisible: previous,
                ownBundleIdentifier: ownBundleIdentifier
            )
            self.visibleApps = visible
            self.context?.configStore.setModuleValue(
                moduleID: self.id,
                key: "visibleApps",
                value: .array(visible.sorted().map { .string($0) })
            )

            RigMenuBarVisibilityActivate(
                MenuBarVisibilityPlan.allSystemItems.map { NSNumber(value: $0) },
                visible.sorted()
            ) { assertion, error in
                MainActor.assumeIsolated {
                    self.finishAppVisibility(
                        request: request,
                        assertion: assertion.map { $0 as AnyObject },
                        error: error,
                        interactive: interactive
                    )
                }
            }
        }
    }

    private func finishAppVisibility(request: Int, assertion: AnyObject?, error: Error?, interactive: Bool) {
        guard request == visibilityRequest, state.isCollapsed else {
            // The user expanded again before the system answered.
            RigMenuBarVisibilityInvalidate(assertion)
            return
        }
        guard let assertion else {
            failAppVisibility(message: error?.localizedDescription ?? "The system refused", interactive: interactive)
            return
        }
        RigMenuBarVisibilityInvalidate(visibilityAssertion)
        visibilityAssertion = assertion
        startClockWatch()
    }

    private func captureDidStart() {
        guard state.isCollapsed, visibilityAssertion != nil else { return }
        // Stay expanded so the capsule stays in view; the next collapse hides as usual.
        setCollapsed(false, scheduleAutoCollapse: false, interactive: false)
    }

    private func startClockWatch() {
        guard clockClickMonitor == nil, clockItem != nil else { return }
        clockClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            let location = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                self?.handleClickWhileHidden(at: location)
            }
        }
    }

    private func stopClockWatch() {
        if let monitor = clockClickMonitor {
            NSEvent.removeMonitor(monitor)
            clockClickMonitor = nil
        }
    }

    private func handleClickWhileHidden(at location: NSPoint) {
        guard visibilityAssertion != nil, let clock = clockItem,
              let primaryHeight = NSScreen.screens.first?.frame.height else { return }
        // Accessibility frames have a top-left origin on the primary display.
        let point = CGPoint(x: location.x, y: primaryHeight - location.y)
        // macOS takes clicks a few points past the clock's frame (Hidden Bar measured 6 pt).
        guard point.x >= clock.frame.minX - 6, point.x <= clock.frame.maxX + 24,
              point.y >= 0, point.y <= clock.frame.maxY + 6 else { return }

        setCollapsed(false, scheduleAutoCollapse: true, interactive: false)
    }

    private func failAppVisibility(message: String, interactive: Bool) {
        setCollapsed(false, scheduleAutoCollapse: false, interactive: false)
        if interactive {
            HUDController.shared.show(
                symbol: "exclamationmark.triangle.fill",
                title: "Couldn't hide icons",
                subtitle: message,
                duration: 2.2
            )
        }
    }

    private func releaseAppVisibility() {
        visibilityRequest += 1
        stopClockWatch()
        RigMenuBarVisibilityInvalidate(visibilityAssertion)
        visibilityAssertion = nil
    }

    private func updateToggleChevron(collapsed: Bool) {
        guard let button = toggleItem?.button else { return }
        let symbolName = collapsed ? "chevron.left" : "chevron.right"
        button.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Menu Bar Manager")
        button.image?.isTemplate = true
    }

    private func scheduleAutoCollapseIfNeeded() {
        autoCollapseTimer?.invalidate()
        autoCollapseTimer = nil
        guard !state.isCollapsed, !state.isSearchBarOpen, autoCollapseSeconds > 0 else { return }
        autoCollapseTimer = Timer.scheduledTimer(withTimeInterval: autoCollapseSeconds, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.state.isSearchBarOpen else { return }
                self.setCollapsed(true, scheduleAutoCollapse: false, interactive: false)
            }
        }
    }

    private func reconfigurePointerMonitors() {
        removePointerMonitors()
        guard hoverRevealEnabled || scrollRevealEnabled else { return }

        var mask: NSEvent.EventTypeMask = []
        if hoverRevealEnabled { mask.insert(.mouseMoved) }
        if scrollRevealEnabled { mask.insert(.scrollWheel) }

        globalPointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            let type = event.type
            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY
            let location = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                self?.handlePointerEvent(type: type, location: location, deltaX: dx, deltaY: dy)
            }
        }

        localPointerMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            let type = event.type
            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY
            let location = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                self?.handlePointerEvent(type: type, location: location, deltaX: dx, deltaY: dy)
            }
            return event
        }
    }

    private func removePointerMonitors() {
        hoverDwellTask?.cancel()
        hoverDwellTask = nil
        if let m = globalPointerMonitor {
            NSEvent.removeMonitor(m)
            globalPointerMonitor = nil
        }
        if let m = localPointerMonitor {
            NSEvent.removeMonitor(m)
            localPointerMonitor = nil
        }
    }

    private func screenForMouseLocation(_ loc: NSPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(loc) }
            ?? NSScreen.screens.first { loc.x >= $0.frame.minX && loc.x <= $0.frame.maxX }
            ?? NSScreen.main
    }

    private func isInMenuBarStrip(_ loc: NSPoint) -> Bool {
        guard let screen = screenForMouseLocation(loc) else { return false }
        return loc.y >= screen.frame.maxY - 28 && loc.y <= screen.frame.maxY + 2
    }

    private func handlePointerEvent(type: NSEvent.EventType, location: NSPoint, deltaX: CGFloat, deltaY: CGFloat) {
        guard !state.isSearchBarOpen else { return }

        if type == .mouseMoved && hoverRevealEnabled {
            if isInMenuBarStrip(location) {
                guard state.isCollapsed, hoverDwellTask == nil else { return }
                hoverDwellTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(180))
                    guard !Task.isCancelled, let self else { return }
                    self.hoverDwellTask = nil
                    if self.isInMenuBarStrip(NSEvent.mouseLocation) && self.state.isCollapsed {
                        self.setCollapsed(false, scheduleAutoCollapse: true, interactive: false)
                    }
                }
            } else {
                hoverDwellTask?.cancel()
                hoverDwellTask = nil
            }
            return
        }

        if type == .scrollWheel && scrollRevealEnabled {
            guard isInMenuBarStrip(location) else { return }
            let now = Date()
            guard now.timeIntervalSince(lastScrollTriggerDate) > 0.35 else { return }
            let magnitude = max(abs(deltaX), abs(deltaY))
            guard magnitude >= 2.0 else { return }

            lastScrollTriggerDate = now
            if state.isCollapsed {
                setCollapsed(false, scheduleAutoCollapse: true, interactive: false)
            } else if deltaY > 2.0 || deltaX > 2.0 {
                setCollapsed(true, scheduleAutoCollapse: false, interactive: false)
            }
        }
    }

    public func toggleSearchBar() {
        if searchPanelController.isVisible {
            hideSearchBar()
        } else {
            openSearchBar()
        }
    }

    public func openSearchBar() {
        autoCollapseTimer?.invalidate()
        autoCollapseTimer = nil

        state.searchQuery = ""
        state.selectedIndex = 0
        refreshMenuBarItems()
        state.isSearchBarOpen = true

        let screen = FloatingPanelController<MenuBarSearchBarView>.screenUnderCursor() ?? NSScreen.main
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let panelWidth: CGFloat = min(680, max(480, vf.width - 64))
        let panelHeight: CGFloat = 340
        let size = NSSize(width: panelWidth, height: panelHeight)
        let origin = NSPoint(
            x: vf.midX - panelWidth / 2,
            y: vf.maxY - panelHeight - 6
        )

        let view = MenuBarSearchBarView(module: self, state: state)
        searchPanelController.showAt(
            origin: origin,
            content: view,
            size: size,
            autoDismiss: true,
            becomeKey: true
        )
    }

    public func hideSearchBar() {
        searchPanelController.hide()
        state.isSearchBarOpen = false
        scheduleAutoCollapseIfNeeded()
    }

    public func refreshMenuBarItems() {
        guard MenuBarAccessibility.canReadAllApps() else {
            scanTask?.cancel()
            state.items = []
            state.isScanning = false
            state.needsAccessibility = true
            return
        }
        state.needsAccessibility = false
        state.isScanning = true
        let apps = MenuBarAccessibility.runningApps(excluding: ProcessInfo.processInfo.processIdentifier)
        scanTask?.cancel()
        scanTask = Task { @MainActor [weak self] in
            let items = await Task.detached(priority: .userInitiated) {
                MenuBarAccessibility.scan(apps)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.state.items = self.annotated(items)
            self.state.isScanning = false
            if self.state.selectedIndex >= self.state.filteredItems.count {
                self.state.selectedIndex = max(0, self.state.filteredItems.count - 1)
            }
        }
    }

    private func annotated(_ items: [MenuBarExtraItem]) -> [MenuBarExtraItem] {
        let dividerFrame = dividerItem?.button?.window?.frame

        var notchMinX: CGFloat?
        var notchMaxX: CGFloat?
        if let screen = NSScreen.main,
           let leftAux = screen.auxiliaryTopLeftArea,
           let rightAux = screen.auxiliaryTopRightArea,
           rightAux.minX > leftAux.maxX {
            notchMinX = leftAux.maxX
            notchMaxX = rightAux.minX
        }

        return items.map { item in
            var item = item
            switch hidingMethod {
            case .statusItemLength:
                // Collapsed, the divider reaches from far off the left edge up to the toggle.
                let leftOfDivider = dividerFrame.map { item.frame.midX < $0.maxX } ?? false
                item.isHidden = state.isCollapsed && (item.frame.maxX <= 0 || leftOfDivider)
            case .appVisibility:
                let kept = item.isSystemItem || (item.bundleIdentifier.map { visibleApps.contains($0) } ?? false)
                item.isHidden = state.isCollapsed && !kept
            case .needsApplicationsFolder, .unavailable:
                item.isHidden = false
            }
            if let nMin = notchMinX, let nMax = notchMaxX {
                item.isBehindNotch = (item.frame.maxX > nMin && item.frame.minX < nMax)
                    || (item.frame.midX >= nMin && item.frame.midX <= nMax)
            }
            return item
        }
        .sorted { lhs, rhs in
            if abs(lhs.frame.minX - rhs.frame.minX) > 1 {
                return lhs.frame.minX < rhs.frame.minX
            }
            return lhs.ownerName.localizedCaseInsensitiveCompare(rhs.ownerName) == .orderedAscending
        }
    }

    public func icon(for item: MenuBarExtraItem) -> NSImage {
        if let app = NSRunningApplication(processIdentifier: item.ownerPID), let icon = app.icon {
            return icon
        }
        if let bundleID = item.bundleIdentifier,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSImage(systemSymbolName: "app.dashed", accessibilityDescription: item.ownerName) ?? NSImage()
    }

    public func requestAccessibility() {
        context?.permissionCenter.request(.accessibility)
    }

    public func activateItem(_ item: MenuBarExtraItem) {
        hideSearchBar()

        guard MenuBarAccessibility.canReadAllApps() else {
            HUDController.shared.show(
                symbol: "hand.raised.fill",
                title: "Allow Accessibility",
                subtitle: "Required to click menu bar items",
                duration: 2.2
            )
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            // A hidden item can't open its menu, and on macOS 27 the clock ignores presses
            // while icons are hidden, so bring the icons back first.
            if item.isHidden || (item.isClock && self.visibilityAssertion != nil) {
                self.setCollapsed(false, scheduleAutoCollapse: true, interactive: false)
                try? await Task.sleep(for: .milliseconds(350))
            }

            let outcome = await Task.detached(priority: .userInitiated) {
                MenuBarAccessibility.press(item)
            }.value
            if case .pressed = outcome { return }

            let frame = await Task.detached(priority: .userInitiated) {
                MenuBarAccessibility.currentFrame(of: item)
            }.value
            if let frame, frame.minX >= 0, frame.width > 0, !item.isBehindNotch {
                self.synthesizeClick(at: CGPoint(x: frame.midX, y: frame.midY))
            } else {
                HUDController.shared.show(
                    symbol: "menubar.rectangle",
                    title: item.ownerName,
                    subtitle: "Item did not expose a clickable menu bar action",
                    duration: 1.6
                )
            }
        }
    }

    private func synthesizeClick(at point: CGPoint) {
        let originalPos = CGEvent(source: nil)?.location
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
              let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) else {
            return
        }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)

        if let originalPos {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                if let moveBack = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: originalPos, mouseButton: .left) {
                    moveBack.post(tap: .cghidEventTap)
                }
            }
        }
    }

    public func makeSettingsView(_ context: ModuleSettingsContext) -> AnyView {
        AnyView(MenuBarSettingsView(module: self, state: state, context: context))
    }

    public func makeControls(_ context: ModuleSettingsContext) -> [ControlCenterItem] {
        [ControlCenterItem(id: "menuBar") {
            MenuBarControlTile(module: self, state: state)
        }]
    }
}

private struct MenuBarControlTile: View {
    let module: MenuBarManagerModule
    let state: MenuBarState

    var body: some View {
        ControlTile(
            "Menu Bar",
            status: state.isCollapsed ? "Hidden" : "Shown",
            symbolName: "menubar.rectangle",
            isOn: state.isCollapsed,
            action: { module.setCollapsed(!state.isCollapsed, scheduleAutoCollapse: true, interactive: true) }
        ) {
            Button("Search Menu Bar…") {
                module.openSearchBar()
            }
        }
    }
}

private struct MenuBarSettingsView: View {
    let module: MenuBarManagerModule
    let state: MenuBarState
    let context: ModuleContext

    private var configStore: ConfigStore { context.configStore }

    private var autoCollapse: Int {
        // M13: a hand-edited NaN or 1e30 must not trap while the settings view renders.
        Int(clamping: configStore.moduleValue(moduleID: RigModuleID.menuBar, key: "autoCollapseSeconds")?.doubleValue ?? 10, in: 0...3600, nanDefault: 10)
    }

    private var hoverReveal: Bool {
        configStore.moduleValue(moduleID: RigModuleID.menuBar, key: "hoverReveal")?.boolValue ?? false
    }

    private var scrollReveal: Bool {
        configStore.moduleValue(moduleID: RigModuleID.menuBar, key: "scrollReveal")?.boolValue ?? false
    }

    private var appVisibilityFooter: String {
        var text = "Hold ⌘ and drag icons to the left of the divider to hide them. On this version of macOS, Rig hides whole apps: an app stays visible if any of its icons is right of the divider."
        // macOS 27.3 added a menu bar indicator for apps that control other apps. The
        // system's visibility restriction hides it along with the other icons.
        if ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)) {
            text += " While icons are hidden, macOS also hides the indicator that shows when an app is controlling other apps."
        }
        return text
    }

    var body: some View {
        Section {
            if !state.isDividerPositionedCorrectly {
                SettingsNotice("Move the divider to the left of the arrow", actionTitle: "Check Again") {
                    module.recheckDividerOrder()
                }
            }
            if state.hidingMethod == .unavailable {
                SettingsNotice("This version of macOS doesn't let apps hide menu bar icons. Search still works.")
            }
            if state.hidingMethod == .needsApplicationsFolder {
                SettingsNotice("Move Rig to the Applications folder to hide icons. On this version of macOS, apps elsewhere would hide their own icons too. Search still works.")
            }
            Picker("Hide icons", selection: Binding(
                get: { autoCollapse },
                set: { configStore.setModuleValue(moduleID: RigModuleID.menuBar, key: "autoCollapseSeconds", value: .number(Double($0))) }
            )) {
                Text("Manually").tag(0)
                Text("After 5 seconds").tag(5)
                Text("After 10 seconds").tag(10)
                Text("After 20 seconds").tag(20)
                Text("After 30 seconds").tag(30)
            }
            SettingsToggle("Show when pointer is over the menu bar", isOn: Binding(
                get: { hoverReveal },
                set: { configStore.setModuleValue(moduleID: RigModuleID.menuBar, key: "hoverReveal", value: .bool($0)) }
            ))
            SettingsToggle("Show when scrolling over the menu bar", isOn: Binding(
                get: { scrollReveal },
                set: { configStore.setModuleValue(moduleID: RigModuleID.menuBar, key: "scrollReveal", value: .bool($0)) }
            ))
            if !context.permissionCenter.accessibilityGranted {
                PermissionNotice(.accessibility, center: context.permissionCenter)
            }
        } footer: {
            switch state.hidingMethod {
            case .appVisibility:
                Text(appVisibilityFooter)
            case .statusItemLength, .needsApplicationsFolder, .unavailable:
                Text("Hold ⌘ and drag icons to the left of the divider to hide them.")
            }
        }
        .onAppear {
            module.recheckDividerOrder()
        }
    }
}

private struct MenuBarSearchBarView: View {
    let module: MenuBarManagerModule
    @Bindable var state: MenuBarState
    @FocusState private var searchFocused: Bool

    var body: some View {
        let filtered = state.filteredItems

        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)

                TextField("Search Menu Bar", text: $state.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .focused($searchFocused)
                    .onSubmit {
                        activateSelected(from: filtered)
                    }
                    .onChange(of: state.searchQuery) { _, _ in
                        state.selectedIndex = 0
                    }

                if !state.searchQuery.isEmpty {
                    Button {
                        state.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            if state.needsAccessibility {
                VStack(spacing: 8) {
                    Image(systemName: "hand.raised")
                        .font(.title)
                        .foregroundStyle(.tertiary)
                    Text("Rig needs Accessibility for all apps to list menu bar items.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Open System Settings…") {
                        module.requestAccessibility()
                    }
                }
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filtered.isEmpty {
                VStack(spacing: 6) {
                    if state.isScanning && state.items.isEmpty {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "menubar.rectangle")
                            .font(.title)
                            .foregroundStyle(.tertiary)
                        Text(state.items.isEmpty ? "No menu bar items" : "No matches")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(filtered.enumerated()), id: \.element.id) { index, item in
                                itemRow(item: item, isSelected: index == state.selectedIndex)
                                    .id(item.id)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        state.selectedIndex = index
                                        module.activateItem(item)
                                    }
                            }
                        }
                        .padding(8)
                    }
                    .onChange(of: state.selectedIndex) { _, newValue in
                        if newValue >= 0 && newValue < filtered.count {
                            withAnimation(.easeOut(duration: 0.12)) {
                                proxy.scrollTo(filtered[newValue].id, anchor: .center)
                            }
                        }
                    }
                }
            }

            KeyHintBar([
                KeyHint("↑↓", "Navigate"),
                KeyHint("↩", "Click"),
                KeyHint("Esc", "Close")
            ])
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .panelSurface()
        .onAppear {
            searchFocused = true
        }
        .onKeyPress(.downArrow) {
            guard !filtered.isEmpty else { return .ignored }
            state.selectedIndex = min(filtered.count - 1, state.selectedIndex + 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            guard !filtered.isEmpty else { return .ignored }
            state.selectedIndex = max(0, state.selectedIndex - 1)
            return .handled
        }
        .onKeyPress(.return) {
            activateSelected(from: filtered)
            return .handled
        }
        .onKeyPress(.escape) {
            module.hideSearchBar()
            return .handled
        }
    }

    private func itemRow(item: MenuBarExtraItem, isSelected: Bool) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: module.icon(for: item))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 22, height: 22)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.ownerName)
                    .font(.body)
                    .lineLimit(1)
                if let sub = item.subtitle {
                    Text(sub)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            if item.isBehindNotch {
                Text("Notch")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if item.isHidden {
                Text("Hidden")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(isSelected ? Color.accentColor.opacity(0.18) : Color.clear, in: .rect(cornerRadius: 8))
    }

    private func activateSelected(from filtered: [MenuBarExtraItem]) {
        guard !filtered.isEmpty else { return }
        let idx = max(0, min(filtered.count - 1, state.selectedIndex))
        module.activateItem(filtered[idx])
    }
}
