import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import CoreKit
import CoreUI
import Observation
import SwiftUI

public struct MenuBarExtraItem: Identifiable, Hashable, Sendable {
    public var id: CGWindowID { windowID }
    public let windowID: CGWindowID
    public let ownerPID: pid_t
    public let ownerName: String
    public let windowTitle: String
    public let bundleIdentifier: String?
    public let bounds: CGRect
    public let isOnScreen: Bool
    public let isHidden: Bool
    public let isBehindNotch: Bool

    public var subtitle: String? {
        let trimmed = windowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.caseInsensitiveCompare(ownerName) == .orderedSame || trimmed.hasPrefix("Item-") {
            return nil
        }
        return trimmed
    }
}

@MainActor
@Observable
public final class MenuBarState {
    public var isCollapsed: Bool = false
    public var isDividerPositionedCorrectly: Bool = true
    public var isSearchBarOpen: Bool = false
    public var items: [MenuBarExtraItem] = []
    public var searchQuery: String = ""
    public var selectedIndex: Int = 0

    public var filteredItems: [MenuBarExtraItem] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return items }
        return items.filter { item in
            item.ownerName.localizedCaseInsensitiveContains(q)
                || item.windowTitle.localizedCaseInsensitiveContains(q)
                || (item.bundleIdentifier?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }
}

@MainActor
public final class MenuBarManagerModule: UtilityModule {
    public static let toggleActionID = "menuBar.toggle"
    public static let searchActionID = "menuBar.search"

    public let id = RigModuleID.menuBar
    public let name = "Menu Bar"
    public let symbolName = "menubar.rectangle"
    public let requiredPermissions: Set<SystemPermission> = []
    public let optionalPermissions: Set<SystemPermission> = [.accessibility, .screenRecording]
    public let supportsControlCenter = true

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

    private static let collapsedDividerLength: CGFloat = 10_000
    private static let expandedDividerLength: CGFloat = 16

    public init() {
        searchPanelController.onDismiss = { [weak self] in
            self?.state.isSearchBarOpen = false
            self?.scheduleAutoCollapseIfNeeded()
        }
    }

    public func start(context: ModuleContext) async throws {
        self.context = context
        loadSettings(from: context.configStore)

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

    public func stop() async {
        startupRestoreTask?.cancel()
        startupRestoreTask = nil
        hoverDwellTask?.cancel()
        hoverDwellTask = nil
        autoCollapseTimer?.invalidate()
        autoCollapseTimer = nil
        removePointerMonitors()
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

    public func reloadConfig(context: ModuleContext) async {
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
                dividerItem?.length = Self.expandedDividerLength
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
        }

        state.isCollapsed = collapsed
        dividerItem?.length = collapsed ? Self.collapsedDividerLength : Self.expandedDividerLength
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
        let excludedWindowIDs: Set<CGWindowID> = Set([
            toggleItem?.button?.window?.windowNumber,
            dividerItem?.button?.window?.windowNumber
        ].compactMap { num -> CGWindowID? in
            guard let num, num > 0 else { return nil }
            return CGWindowID(num)
        })

        let dividerScreenX = dividerItem?.button?.window?.frame.maxX
        let primaryScreen = NSScreen.screens.first
        let primaryHeight = primaryScreen?.frame.height ?? 900

        var notchMinX: CGFloat?
        var notchMaxX: CGFloat?
        if let screen = NSScreen.main,
           let leftAux = screen.auxiliaryTopLeftArea,
           let rightAux = screen.auxiliaryTopRightArea,
           rightAux.minX > leftAux.maxX {
            notchMinX = leftAux.maxX
            notchMaxX = rightAux.minX
        }

        let statusLevel = Int(CGWindowLevelForKey(.statusWindow))
        guard let rawList = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            state.items = []
            return
        }

        let myPID = ProcessInfo.processInfo.processIdentifier
        var seenWindowIDs = Set<CGWindowID>()
        var results: [MenuBarExtraItem] = []

        for info in rawList {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == statusLevel else { continue }
            guard let windowNumber = info[kCGWindowNumber as String] as? Int else { continue }
            let wid = CGWindowID(windowNumber)
            guard !excludedWindowIDs.contains(wid), seenWindowIDs.insert(wid).inserted else { continue }

            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0
            guard alpha > 0.01 else { continue }

            guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else {
                continue
            }

            guard bounds.width >= 6, bounds.width <= 420, bounds.height >= 8, bounds.height <= 48 else {
                continue
            }

            let pid = pid_t((info[kCGWindowOwnerPID as String] as? Int32) ?? 0)
            guard pid > 0 else { continue }

            let ownerNameRaw = (info[kCGWindowOwnerName as String] as? String) ?? ""
            let app = NSRunningApplication(processIdentifier: pid)
            let ownerName = ownerNameRaw.isEmpty ? (app?.localizedName ?? "Unknown") : ownerNameRaw
            let windowTitle = (info[kCGWindowName as String] as? String) ?? ""

            if ownerName == "Window Server" || ownerName == "Dock" {
                continue
            }
            if pid == myPID && bounds.width > 500 {
                continue
            }

            let isOnScreen = (info[kCGWindowIsOnscreen as String] as? Bool) ?? false

            let isBehindNotch: Bool = {
                guard let nMin = notchMinX, let nMax = notchMaxX else { return false }
                let itemMidX = bounds.midX
                return (bounds.maxX > nMin && bounds.minX < nMax) || (itemMidX >= nMin && itemMidX <= nMax)
            }()

            let isLeftOfCollapsedDivider: Bool = {
                guard state.isCollapsed else { return false }
                if bounds.origin.x < 0 || !isOnScreen { return true }
                if let divX = dividerScreenX, bounds.maxX <= divX { return true }
                return false
            }()

            let isPlausibleMenuBarY = bounds.origin.y >= -48 && bounds.origin.y <= primaryHeight
            guard isPlausibleMenuBarY else { continue }

            results.append(MenuBarExtraItem(
                windowID: wid,
                ownerPID: pid,
                ownerName: ownerName,
                windowTitle: windowTitle,
                bundleIdentifier: app?.bundleIdentifier,
                bounds: bounds,
                isOnScreen: isOnScreen,
                isHidden: !isOnScreen || bounds.origin.x < 0 || isLeftOfCollapsedDivider,
                isBehindNotch: isBehindNotch
            ))
        }

        results.sort { lhs, rhs in
            if abs(lhs.bounds.origin.x - rhs.bounds.origin.x) > 1 {
                return lhs.bounds.origin.x < rhs.bounds.origin.x
            }
            return lhs.ownerName.localizedCaseInsensitiveCompare(rhs.ownerName) == .orderedAscending
        }

        state.items = results
        if state.selectedIndex >= state.filteredItems.count {
            state.selectedIndex = max(0, state.filteredItems.count - 1)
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

    public func activateItem(_ item: MenuBarExtraItem) {
        hideSearchBar()

        if AXIsProcessTrusted(), performAXPress(for: item) {
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.state.isCollapsed || item.isHidden {
                self.setCollapsed(false, scheduleAutoCollapse: true, interactive: false)
                try? await Task.sleep(for: .milliseconds(220))
            }

            let liveBounds = self.liveBounds(for: item.windowID) ?? item.bounds
            let onScreen = liveBounds.origin.x >= 0 && liveBounds.width > 0 && liveBounds.height > 0

            if onScreen && !item.isBehindNotch {
                self.synthesizeClick(at: CGPoint(x: liveBounds.midX, y: liveBounds.midY))
            } else if !AXIsProcessTrusted() {
                HUDController.shared.show(
                    symbol: "hand.raised.fill",
                    title: "Enable Accessibility",
                    subtitle: "Required to click hidden or notch-covered items",
                    duration: 2.2
                )
            } else {
                if !self.performAXPress(for: item) {
                    HUDController.shared.show(
                        symbol: "menubar.rectangle",
                        title: item.ownerName,
                        subtitle: "Item did not expose a clickable menu bar action",
                        duration: 1.6
                    )
                }
            }
        }
    }

    private func performAXPress(for item: MenuBarExtraItem) -> Bool {
        let appElement = AXUIElementCreateApplication(item.ownerPID)
        var extrasValue: CFTypeRef?
        let extrasErr = AXUIElementCopyAttributeValue(appElement, kAXExtrasMenuBarAttribute as CFString, &extrasValue)
        guard extrasErr == .success, let extrasRef = extrasValue,
              CFGetTypeID(extrasRef) == AXUIElementGetTypeID() else {
            return false
        }
        let extrasBar = extrasRef as! AXUIElement

        var childrenValue: CFTypeRef?
        let childrenErr = AXUIElementCopyAttributeValue(extrasBar, kAXChildrenAttribute as CFString, &childrenValue)
        guard childrenErr == .success, let children = childrenValue as? [AXUIElement], !children.isEmpty else {
            return false
        }

        let targetChild: AXUIElement
        if children.count == 1 {
            targetChild = children[0]
        } else {
            targetChild = bestMatchingAXChild(from: children, for: item) ?? children[0]
        }

        let pressErr = AXUIElementPerformAction(targetChild, kAXPressAction as CFString)
        return pressErr == .success
    }

    private func bestMatchingAXChild(from children: [AXUIElement], for item: MenuBarExtraItem) -> AXUIElement? {
        let wantedTitle = item.windowTitle.trimmingCharacters(in: .whitespacesAndNewlines)

        if !wantedTitle.isEmpty && !wantedTitle.hasPrefix("Item-") {
            for child in children {
                let title = axStringAttribute(child, kAXTitleAttribute)
                let desc = axStringAttribute(child, kAXDescriptionAttribute)
                let subrole = axStringAttribute(child, kAXSubroleAttribute)
                if title?.localizedCaseInsensitiveContains(wantedTitle) == true
                    || desc?.localizedCaseInsensitiveContains(wantedTitle) == true
                    || subrole?.localizedCaseInsensitiveContains(wantedTitle) == true {
                    return child
                }
            }
        }

        var best: AXUIElement?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for child in children {
            if let pos = axPositionAttribute(child) {
                let dist = abs(pos.x - item.bounds.origin.x)
                if dist < bestDistance {
                    bestDistance = dist
                    best = child
                }
            }
        }
        return best
    }

    private func axStringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private func axPositionAttribute(_ element: AXUIElement) -> CGPoint? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &value) == .success,
              let val = value,
              CFGetTypeID(val) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        if AXValueGetValue(val as! AXValue, .cgPoint, &point) {
            return point
        }
        return nil
    }

    private func liveBounds(for windowID: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let first = list.first,
              let boundsDict = first[kCGWindowBounds as String] as? [String: Any] else {
            return nil
        }
        return CGRect(dictionaryRepresentation: boundsDict as CFDictionary)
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

    public func makeSettingsView(context: ModuleContext) -> AnyView {
        AnyView(MenuBarSettingsView(module: self, state: state, context: context))
    }

    public func makeControls(context: ModuleContext) -> [ControlCenterItem] {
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
        Int(configStore.moduleValue(moduleID: RigModuleID.menuBar, key: "autoCollapseSeconds")?.doubleValue ?? 10)
    }

    private var hoverReveal: Bool {
        configStore.moduleValue(moduleID: RigModuleID.menuBar, key: "hoverReveal")?.boolValue ?? false
    }

    private var scrollReveal: Bool {
        configStore.moduleValue(moduleID: RigModuleID.menuBar, key: "scrollReveal")?.boolValue ?? false
    }

    var body: some View {
        Section {
            if !state.isDividerPositionedCorrectly {
                SettingsNotice("Move the divider to the left of the arrow", actionTitle: "Check Again") {
                    module.recheckDividerOrder()
                }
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
            Text("Hold ⌘ and drag icons to the left of the divider to hide them.")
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

            if filtered.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "menubar.rectangle")
                        .font(.title)
                        .foregroundStyle(.tertiary)
                    Text(state.items.isEmpty ? "No menu bar items" : "No matches")
                        .font(.callout)
                        .foregroundStyle(.secondary)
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
