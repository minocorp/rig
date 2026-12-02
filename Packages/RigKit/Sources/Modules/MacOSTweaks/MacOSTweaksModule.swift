import AppKit
@preconcurrency import ApplicationServices
@preconcurrency import Carbon
import CoreGraphics
import Observation
import SwiftUI
import CoreKit
import CoreUI
import PlatformCBridge
import os

public enum CmdQGuardMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case hold = "hold"
    case doubleTap = "doubleTap"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .hold: return "Hold ⌘Q"
        case .doubleTap: return "Double-Tap ⌘Q"
        }
    }
}

private struct MacOSTweaksConfig: Codable, Equatable, Sendable {
    var cmdQGuardEnabled: Bool
    var cmdQGuardMode: CmdQGuardMode
    var cmdQHoldDuration: Double
    var finderCutMoveEnabled: Bool
    var finderReturnOpensEnabled: Bool
    var finderDeleteToTrashEnabled: Bool
    var finderCopyPathEnabled: Bool
    var quitOnLastWindowBundleIDs: [String]
    var hideDesktopIcons: Bool

    static let defaultValue = MacOSTweaksConfig(
        cmdQGuardEnabled: true,
        cmdQGuardMode: .hold,
        cmdQHoldDuration: 0.8,
        finderCutMoveEnabled: true,
        finderReturnOpensEnabled: false,
        finderDeleteToTrashEnabled: false,
        finderCopyPathEnabled: true,
        quitOnLastWindowBundleIDs: [],
        hideDesktopIcons: false
    )

    init(
        cmdQGuardEnabled: Bool = true,
        cmdQGuardMode: CmdQGuardMode = .hold,
        cmdQHoldDuration: Double = 0.8,
        finderCutMoveEnabled: Bool = true,
        finderReturnOpensEnabled: Bool = false,
        finderDeleteToTrashEnabled: Bool = false,
        finderCopyPathEnabled: Bool = true,
        quitOnLastWindowBundleIDs: [String] = [],
        hideDesktopIcons: Bool = false
    ) {
        self.cmdQGuardEnabled = cmdQGuardEnabled
        self.cmdQGuardMode = cmdQGuardMode
        self.cmdQHoldDuration = cmdQHoldDuration
        self.finderCutMoveEnabled = finderCutMoveEnabled
        self.finderReturnOpensEnabled = finderReturnOpensEnabled
        self.finderDeleteToTrashEnabled = finderDeleteToTrashEnabled
        self.finderCopyPathEnabled = finderCopyPathEnabled
        self.quitOnLastWindowBundleIDs = quitOnLastWindowBundleIDs
        self.hideDesktopIcons = hideDesktopIcons
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.cmdQGuardEnabled = try c.decodeIfPresent(Bool.self, forKey: .cmdQGuardEnabled) ?? true
        self.cmdQGuardMode = try c.decodeIfPresent(CmdQGuardMode.self, forKey: .cmdQGuardMode) ?? .hold
        self.cmdQHoldDuration = try c.decodeIfPresent(Double.self, forKey: .cmdQHoldDuration) ?? 0.8
        self.finderCutMoveEnabled = try c.decodeIfPresent(Bool.self, forKey: .finderCutMoveEnabled) ?? true
        self.finderReturnOpensEnabled = try c.decodeIfPresent(Bool.self, forKey: .finderReturnOpensEnabled) ?? false
        self.finderDeleteToTrashEnabled = try c.decodeIfPresent(Bool.self, forKey: .finderDeleteToTrashEnabled) ?? false
        self.finderCopyPathEnabled = try c.decodeIfPresent(Bool.self, forKey: .finderCopyPathEnabled) ?? true
        self.quitOnLastWindowBundleIDs = try c.decodeIfPresent([String].self, forKey: .quitOnLastWindowBundleIDs) ?? []
        self.hideDesktopIcons = try c.decodeIfPresent(Bool.self, forKey: .hideDesktopIcons) ?? false
    }
}

private struct TweaksTapState: Sendable {
    var frontmostPID: pid_t = 0
    var frontmostBundleID: String = ""
    var frontmostAppName: String = ""
    var ownPID: pid_t = getpid()

    // Cmd+Q Guard
    var cmdQEnabled: Bool = true
    var cmdQMode: CmdQGuardMode = .hold
    var cmdQHoldDuration: Double = 0.8
    var cmdQHoldActive: Bool = false
    var cmdQHoldSession: UInt64 = 0
    var cmdQLastTapTime: CFAbsoluteTime = 0
    var cmdQLastTapPID: pid_t = 0

    // Finder Power Tweaks
    var finderCutMove: Bool = true
    var finderReturnOpens: Bool = false
    var finderDeleteToTrash: Bool = false
    var finderCopyPath: Bool = true
    var pendingFinderCut: Bool = false

    // Clean Keyboard & Media Lock
    var cleanLockActive: Bool = false
    var escHoldActive: Bool = false
    var escHoldSession: UInt64 = 0
}

private final class AXWindowObserverEntry {
    let pid: pid_t
    let observer: AXObserver
    let appElement: AXUIElement
    let onEvent: @MainActor (pid_t, String) -> Void

    init(
        pid: pid_t,
        observer: AXObserver,
        appElement: AXUIElement,
        onEvent: @escaping @MainActor (pid_t, String) -> Void
    ) {
        self.pid = pid
        self.observer = observer
        self.appElement = appElement
        self.onEvent = onEvent
    }
}

private let rigTweaksAXCallback: AXObserverCallback = { _, _, notification, refcon in
    guard let refcon else { return }
    let entry = Unmanaged<AXWindowObserverEntry>.fromOpaque(refcon).takeUnretainedValue()
    let notif = notification as String
    let pid = entry.pid
    let handler = entry.onEvent
    Task { @MainActor in
        handler(pid, notif)
    }
}

@MainActor
@Observable
public final class MacOSTweaksModule: UtilityModule {
    public static let hideDesktopActionID = "macosTweaks.hideDesktopIcons"
    public static let cleanLockActionID = "macosTweaks.cleanKeyboardLock"
    public static let hideOthersActionID = "macosTweaks.hideOtherApps"

    public let id = RigModuleID.macosTweaks
    public let name = "macOS Tweaks"
    public let summary = "Cmd+Q guard, Finder power shortcuts, non-destructive desktop hide, and clean keyboard lock"
    public let category: ModuleCategory = .inputAndTweaks
    public let symbolName = "wrench.and.screwdriver"
    public let keywords = ["tweaks", "cmd+q", "quit guard", "finder", "cut", "paste", "desktop icons", "clean keyboard", "lock", "eject", "trash", "dock"]
    public let requiredPermissions: Set<SystemPermission> = []
    public let optionalPermissions: Set<SystemPermission> = [.accessibility]
    public let supportsControlCenter: Bool = true
    public let defaultControlCenterPinned: Bool = true

    public var defaultHotkeys: [String: HotkeySpec] {
        [
            Self.hideDesktopActionID: HotkeySpec(keyCode: UInt32(kVK_ANSI_D), modifiers: ["control", "option", "command"]),
            Self.cleanLockActionID: HotkeySpec(keyCode: UInt32(kVK_ANSI_L), modifiers: ["control", "option", "command"]),
            Self.hideOthersActionID: HotkeySpec(keyCode: UInt32(kVK_ANSI_H), modifiers: ["control", "option"])
        ]
    }

    public var hotkeyDescriptors: [HotkeyDescriptor] {
        [
            HotkeyDescriptor(
                id: Self.hideDesktopActionID,
                moduleID: id,
                moduleName: name,
                actionTitle: "Toggle Hide Desktop Icons",
                usesCarbonEngine: true
            ),
            HotkeyDescriptor(
                id: Self.cleanLockActionID,
                moduleID: id,
                moduleName: name,
                actionTitle: "Toggle Keyboard Clean Lock",
                usesCarbonEngine: true
            ),
            HotkeyDescriptor(
                id: Self.hideOthersActionID,
                moduleID: id,
                moduleName: name,
                actionTitle: "Hide All Other Apps",
                usesCarbonEngine: true
            )
        ]
    }

    public private(set) var isDesktopIconsHidden: Bool = false
    public private(set) var isCleanLockActive: Bool = false
    public private(set) var cleanLockSecondsRemaining: Int = 0

    private nonisolated static let syntheticEventTag: Int64 = 0x52494754 // 'RIGT'
    private nonisolated static let cleanLockSafetySeconds: Int = 120
    private nonisolated static let escUnlockHoldSeconds: Double = 1.5

    private let tapState = OSAllocatedUnfairLock(initialState: TweaksTapState())
    private let axQueue = DispatchQueue(label: "ai.minocorp.rig.macos-tweaks.ax", qos: .userInitiated)

    private var config: MacOSTweaksConfig = .defaultValue
    private weak var moduleContext: ModuleContext?

    // Cmd+Q hold progress
    private var cmdQHoldTask: Task<Void, Never>?

    // Finder cut tracking
    private var pendingFinderCutChangeCount: Int?

    // Desktop cover windows
    private var desktopCoverWindows: [NSWindow] = []
    private var screenParamsObserver: NSObjectProtocol?
    private var spaceChangeObserver: NSObjectProtocol?

    // Clean lock tasks
    private var escUnlockTask: Task<Void, Never>?
    private var cleanLockSafetyTask: Task<Void, Never>?

    // Workspace & AX window observers (Quit on Last Window)
    private var activateObserver: NSObjectProtocol?
    private var launchObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?
    private var axObservers: [pid_t: AXWindowObserverEntry] = [:]
    private var pidsWithObservedWindows: Set<pid_t> = []
    private var lastWindowCheckTasks: [pid_t: Task<Void, Never>] = [:]

    public init() {}

    public func start(context: ModuleContext) async throws {
        moduleContext = context
        loadConfig(from: context.configStore)
        syncFrontmostAppSnapshot()
        installWorkspaceObservers()
        bindHotkeys(context: context)
        reconcileAccessibilityFeatures(context: context)
        applyDesktopIconOverlay(hidden: config.hideDesktopIcons)
    }

    public func stop() async {
        deactivateCleanLock(showHUD: false)
        cmdQHoldTask?.cancel()
        cmdQHoldTask = nil
        removeEventTapHandlers()
        removeDesktopIconOverlays()
        removeAllAXObservers()
        removeWorkspaceObservers()
        for task in lastWindowCheckTasks.values {
            task.cancel()
        }
        lastWindowCheckTasks.removeAll()
    }

    public func reloadConfig(context: ModuleContext) async {
        loadConfig(from: context.configStore)
        reconcileAccessibilityFeatures(context: context)
        if config.hideDesktopIcons != isDesktopIconsHidden {
            applyDesktopIconOverlay(hidden: config.hideDesktopIcons)
        }
    }

    private func loadConfig(from store: ConfigStore) {
        let cfg = store.decodeModuleConfig(MacOSTweaksConfig.self, moduleID: id, default: .defaultValue)
        config = cfg
        tapState.withLock { state in
            state.cmdQEnabled = cfg.cmdQGuardEnabled
            state.cmdQMode = cfg.cmdQGuardMode
            state.cmdQHoldDuration = max(0.5, min(1.5, cfg.cmdQHoldDuration))
            state.finderCutMove = cfg.finderCutMoveEnabled
            state.finderReturnOpens = cfg.finderReturnOpensEnabled
            state.finderDeleteToTrash = cfg.finderDeleteToTrashEnabled
            state.finderCopyPath = cfg.finderCopyPathEnabled
        }
    }

    private func bindHotkeys(context: ModuleContext) {
        context.hotkeyRegistry.bindCarbonAction(id: Self.hideDesktopActionID) { [weak self] in
            self?.toggleHideDesktopIcons()
        }
        context.hotkeyRegistry.bindCarbonAction(id: Self.cleanLockActionID) { [weak self] in
            self?.toggleCleanLock()
        }
        context.hotkeyRegistry.bindCarbonAction(id: Self.hideOthersActionID) { [weak self] in
            self?.hideOtherApps()
        }
    }

    private func reconcileAccessibilityFeatures(context: ModuleContext) {
        let hasAX = context.permissionCenter.accessibilityGranted
        guard hasAX else {
            removeEventTapHandlers()
            removeAllAXObservers()
            return
        }

        let needCmdQ = config.cmdQGuardEnabled
        if needCmdQ {
            context.eventTap.setKeyHandler(id: "\(id).cmdQGuard", priority: 50) { [weak self] type, keyCode, flags, event in
                guard let self else { return .passThrough }
                return self.handleCmdQGuardEvent(type: type, keyCode: keyCode, flags: flags, event: event)
            }
        } else {
            context.eventTap.setKeyHandler(id: "\(id).cmdQGuard", handler: nil)
        }

        let needFinder = config.finderCutMoveEnabled
            || config.finderReturnOpensEnabled
            || config.finderDeleteToTrashEnabled
            || config.finderCopyPathEnabled
        if needFinder {
            context.eventTap.setKeyHandler(id: "\(id).finderTweaks", priority: 60) { [weak self] type, keyCode, flags, event in
                guard let self else { return .passThrough }
                return self.handleFinderTweaksEvent(type: type, keyCode: keyCode, flags: flags, event: event)
            }
        } else {
            context.eventTap.setKeyHandler(id: "\(id).finderTweaks", handler: nil)
        }

        reconcileQuitOnLastWindowObservers()
    }

    private func removeEventTapHandlers() {
        moduleContext?.eventTap.setKeyHandler(id: "\(id).cmdQGuard", handler: nil)
        moduleContext?.eventTap.setKeyHandler(id: "\(id).finderTweaks", handler: nil)
        moduleContext?.eventTap.setKeyHandler(id: "\(id).cleanLock", handler: nil)
        moduleContext?.eventTap.setMediaKeyHandler(id: "\(id).cleanLockMedia", handler: nil)
    }

    // MARK: - Workspace Observers

    private func syncFrontmostAppSnapshot() {
        guard let front = NSWorkspace.shared.frontmostApplication else { return }
        let pid = front.processIdentifier
        let bundle = front.bundleIdentifier ?? ""
        let appName = front.localizedName ?? "App"
        tapState.withLock { state in
            state.frontmostPID = pid
            state.frontmostBundleID = bundle
            state.frontmostAppName = appName
        }
    }

    private func installWorkspaceObservers() {
        removeWorkspaceObservers()
        let ws = NSWorkspace.shared.notificationCenter

        activateObserver = ws.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            let pid = app.processIdentifier
            let bundle = app.bundleIdentifier ?? ""
            let name = app.localizedName ?? "App"
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let cutCount = self.pendingFinderCutChangeCount,
                   NSPasteboard.general.changeCount != cutCount {
                    self.pendingFinderCutChangeCount = nil
                    self.tapState.withLock { $0.pendingFinderCut = false }
                }
                self.tapState.withLock { state in
                    state.frontmostPID = pid
                    state.frontmostBundleID = bundle
                    state.frontmostAppName = name
                }
            }
        }

        launchObserver = ws.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            let pid = app.processIdentifier
            let bundle = app.bundleIdentifier ?? ""
            Task { @MainActor [weak self] in
                self?.handleAppLaunched(pid: pid, bundleID: bundle)
            }
        }

        terminateObserver = ws.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            let pid = app.processIdentifier
            Task { @MainActor [weak self] in
                self?.detachAXObserver(for: pid)
            }
        }

        screenParamsObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isDesktopIconsHidden else { return }
                self.rebuildDesktopIconOverlays()
            }
        }

        spaceChangeObserver = ws.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isDesktopIconsHidden else { return }
                self.rebuildDesktopIconOverlays()
            }
        }
    }

    private func removeWorkspaceObservers() {
        let ws = NSWorkspace.shared.notificationCenter
        if let obs = activateObserver { ws.removeObserver(obs); activateObserver = nil }
        if let obs = launchObserver { ws.removeObserver(obs); launchObserver = nil }
        if let obs = terminateObserver { ws.removeObserver(obs); terminateObserver = nil }
        if let obs = spaceChangeObserver { ws.removeObserver(obs); spaceChangeObserver = nil }
        if let obs = screenParamsObserver { NotificationCenter.default.removeObserver(obs); screenParamsObserver = nil }
    }

    // MARK: - 1. Cmd+Q Guard

    private nonisolated func handleCmdQGuardEvent(
        type: CGEventType,
        keyCode: UInt32,
        flags: CGEventFlags,
        event: CGEvent
    ) -> EventTapDecision {
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventTag {
            return .passThrough
        }

        let modMask: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        let mods = flags.intersection(modMask)

        if type == .flagsChanged {
            let cancelSession: Bool = tapState.withLock { state in
                guard state.cmdQHoldActive && !mods.contains(.maskCommand) else { return false }
                state.cmdQHoldActive = false
                state.cmdQHoldSession &+= 1
                return true
            }
            if cancelSession {
                Task { @MainActor [weak self] in self?.cancelCmdQHold() }
            }
            return .passThrough
        }

        if type == .keyUp && keyCode == UInt32(kVK_ANSI_Q) {
            let wasHolding = tapState.withLock { state -> Bool in
                guard state.cmdQHoldActive else { return false }
                state.cmdQHoldActive = false
                state.cmdQHoldSession &+= 1
                return true
            }
            if wasHolding {
                Task { @MainActor [weak self] in self?.cancelCmdQHold() }
                return .swallow
            }
            return .passThrough
        }

        guard type == .keyDown, keyCode == UInt32(kVK_ANSI_Q), mods == .maskCommand else {
            return .passThrough
        }

        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let now = CFAbsoluteTimeGetCurrent()

        enum CmdQDecision {
            case passThrough
            case swallowOnly
            case startHold(session: UInt64, pid: pid_t, appName: String, duration: Double)
            case showDoubleTapPrompt(appName: String)
        }

        let decision: CmdQDecision = tapState.withLock { state in
            guard state.cmdQEnabled,
                  state.frontmostPID != 0,
                  state.frontmostPID != state.ownPID,
                  state.frontmostBundleID != "com.apple.finder" else {
                return .passThrough
            }

            switch state.cmdQMode {
            case .hold:
                if state.cmdQHoldActive {
                    return .swallowOnly
                }
                state.cmdQHoldActive = true
                state.cmdQHoldSession &+= 1
                return .startHold(
                    session: state.cmdQHoldSession,
                    pid: state.frontmostPID,
                    appName: state.frontmostAppName,
                    duration: state.cmdQHoldDuration
                )

            case .doubleTap:
                if isRepeat { return .swallowOnly }
                if state.cmdQLastTapPID == state.frontmostPID && (now - state.cmdQLastTapTime) <= 0.60 {
                    state.cmdQLastTapTime = 0
                    state.cmdQLastTapPID = 0
                    return .passThrough
                }
                state.cmdQLastTapTime = now
                state.cmdQLastTapPID = state.frontmostPID
                return .showDoubleTapPrompt(appName: state.frontmostAppName)
            }
        }

        switch decision {
        case .passThrough:
            return .passThrough
        case .swallowOnly:
            return .swallow
        case .startHold(let session, let pid, let appName, let duration):
            Task { @MainActor [weak self] in
                self?.beginCmdQHold(session: session, pid: pid, appName: appName, duration: duration)
            }
            return .swallow
        case .showDoubleTapPrompt(let appName):
            Task { @MainActor in
                HUDController.shared.show(
                    symbol: "command",
                    title: "Press ⌘Q Again",
                    subtitle: "Quit \(appName)",
                    duration: 0.65
                )
            }
            return .swallow
        }
    }

    private func beginCmdQHold(session: UInt64, pid: pid_t, appName: String, duration: Double) {
        cmdQHoldTask?.cancel()
        let start = CFAbsoluteTimeGetCurrent()
        cmdQHoldTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let elapsed = CFAbsoluteTimeGetCurrent() - start
                let progress = min(1.0, elapsed / max(0.2, duration))
                HUDController.shared.show(
                    symbol: "power",
                    title: "Hold ⌘Q to Quit",
                    value: progress,
                    subtitle: appName,
                    duration: 0.35
                )
                if progress >= 1.0 {
                    let stillMatches = self.tapState.withLock { state -> Bool in
                        guard state.cmdQHoldActive && state.cmdQHoldSession == session else { return false }
                        state.cmdQHoldActive = false
                        return true
                    }
                    if stillMatches {
                        if let app = NSRunningApplication(processIdentifier: pid) {
                            _ = app.terminate()
                        }
                        HUDController.shared.show(
                            symbol: "power",
                            title: "Quitting \(appName)",
                            duration: 0.7
                        )
                    }
                    return
                }
                try? await Task.sleep(for: .milliseconds(45))
            }
        }
    }

    private func cancelCmdQHold() {
        cmdQHoldTask?.cancel()
        cmdQHoldTask = nil
    }

    // MARK: - 2. Finder Power Tweaks

    private nonisolated func handleFinderTweaksEvent(
        type: CGEventType,
        keyCode: UInt32,
        flags: CGEventFlags,
        event: CGEvent
    ) -> EventTapDecision {
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventTag {
            return .passThrough
        }
        guard type == .keyDown else { return .passThrough }

        let state = tapState.withLock { $0 }
        let modMask: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        let mods = flags.intersection(modMask)

        // Copying anywhere or pressing Esc clears pending Finder cut state.
        if (keyCode == UInt32(kVK_ANSI_C) && mods == .maskCommand) || keyCode == UInt32(kVK_Escape) {
            if state.pendingFinderCut {
                tapState.withLock { $0.pendingFinderCut = false }
            }
            return .passThrough
        }

        guard state.frontmostBundleID == "com.apple.finder" else {
            return .passThrough
        }

        let isCut = state.finderCutMove && keyCode == UInt32(kVK_ANSI_X) && mods == .maskCommand
        let isPasteMove = state.finderCutMove && state.pendingFinderCut && keyCode == UInt32(kVK_ANSI_V) && mods == .maskCommand
        let isReturnOpen = state.finderReturnOpens && keyCode == UInt32(kVK_Return) && mods.isEmpty
        let isDeleteTrash = state.finderDeleteToTrash && keyCode == UInt32(kVK_Delete) && mods.isEmpty
        let isCopyPath = state.finderCopyPath && keyCode == UInt32(kVK_ANSI_C) && mods == [.maskCommand, .maskShift]

        guard isCut || isPasteMove || isReturnOpen || isDeleteTrash || isCopyPath else {
            return .passThrough
        }

        // Never intercept while user is renaming a file or typing in Finder search/path fields.
        if Self.isAppEditingText(pid: state.frontmostPID) {
            return .passThrough
        }

        if isCut {
            tapState.withLock { $0.pendingFinderCut = true }
            Self.postSyntheticKey(keyCode: CGKeyCode(kVK_ANSI_C), flags: .maskCommand)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(70))
                self?.recordFinderCutPasteboard()
            }
            return .swallow
        }

        if isPasteMove {
            tapState.withLock { $0.pendingFinderCut = false }
            // Transform ⌘V into native Finder ⌥⌘V ("Move Items Here") preserving Undo & conflict dialogs.
            event.flags = flags.union(.maskAlternate)
            Task { @MainActor [weak self] in
                self?.pendingFinderCutChangeCount = nil
                HUDController.shared.show(symbol: "folder.badge.plus", title: "Moved Items", duration: 0.9)
            }
            return .passThrough
        }

        if isReturnOpen {
            Self.postSyntheticKey(keyCode: CGKeyCode(kVK_ANSI_O), flags: .maskCommand)
            return .swallow
        }

        if isDeleteTrash {
            event.flags = flags.union(.maskCommand)
            return .passThrough
        }

        if isCopyPath {
            // Transform ⌘⇧C into Finder's native ⌥⌘C ("Copy as Pathname").
            event.flags = flags.subtracting(.maskShift).union(.maskAlternate)
            Task { @MainActor in
                HUDController.shared.show(symbol: "doc.on.clipboard", title: "Copied Path", duration: 0.9)
            }
            return .passThrough
        }

        return .passThrough
    }

    private func recordFinderCutPasteboard() {
        let pb = NSPasteboard.general
        let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if urls.isEmpty {
            tapState.withLock { $0.pendingFinderCut = false }
            pendingFinderCutChangeCount = nil
            return
        }
        pendingFinderCutChangeCount = pb.changeCount
        let count = urls.count
        HUDController.shared.show(
            symbol: "scissors",
            title: "Cut \(count) item\(count == 1 ? "" : "s")",
            subtitle: "Press ⌘V to move",
            duration: 1.1
        )
    }

    private nonisolated static func isAppEditingText(pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.035)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focused = focusedRef else {
            return false
        }
        let focusedEl = unsafeDowncast(focused, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(focusedEl, 0.035)
        var roleRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focusedEl, kAXRoleAttribute as CFString, &roleRef) == .success,
              let role = roleRef as? String else {
            return false
        }
        let textRoles: Set<String> = [
            kAXTextFieldRole as String,
            kAXTextAreaRole as String,
            kAXComboBoxRole as String,
            "AXSearchField"
        ]
        return textRoles.contains(role)
    }

    // MARK: - 3. Dock & Window Tweaks (Quit on Last Window Close + Hide Others)

    public func hideOtherApps() {
        NSWorkspace.shared.hideOtherApplications()
        HUDController.shared.show(symbol: "eye.slash", title: "Hid Other Apps", duration: 0.85)
    }

    private func handleAppLaunched(pid: pid_t, bundleID: String) {
        guard moduleContext?.permissionCenter.accessibilityGranted == true,
              config.quitOnLastWindowBundleIDs.contains(bundleID) else {
            return
        }
        attachAXObserver(for: pid)
    }

    private func reconcileQuitOnLastWindowObservers() {
        let desiredSet = Set(config.quitOnLastWindowBundleIDs)
        var desiredPIDs = Set<pid_t>()
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            if let bid = app.bundleIdentifier, desiredSet.contains(bid) {
                desiredPIDs.insert(app.processIdentifier)
            }
        }

        for existingPID in Array(axObservers.keys) where !desiredPIDs.contains(existingPID) {
            detachAXObserver(for: existingPID)
        }
        for pid in desiredPIDs where axObservers[pid] == nil {
            attachAXObserver(for: pid)
        }
    }

    private func attachAXObserver(for pid: pid_t) {
        guard axObservers[pid] == nil else { return }
        var observerRef: AXObserver?
        guard AXObserverCreate(pid, rigTweaksAXCallback, &observerRef) == .success,
              let observer = observerRef else {
            return
        }
        let appEl = AXUIElementCreateApplication(pid)
        let entry = AXWindowObserverEntry(pid: pid, observer: observer, appElement: appEl) { [weak self] eventPID, notif in
            self?.handleObservedWindowEvent(pid: eventPID, notification: notif)
        }
        let refcon = Unmanaged.passUnretained(entry).toOpaque()
        AXObserverAddNotification(observer, appEl, kAXUIElementDestroyedNotification as CFString, refcon)
        AXObserverAddNotification(observer, appEl, kAXWindowCreatedNotification as CFString, refcon)

        let source = AXObserverGetRunLoopSource(observer)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        axObservers[pid] = entry

        // Seed whether the app currently has open standard windows.
        axQueue.async { [weak self] in
            if Self.standardWindowCount(for: pid) > 0 {
                Task { @MainActor [weak self] in
                    self?.pidsWithObservedWindows.insert(pid)
                }
            }
        }
    }

    private func detachAXObserver(for pid: pid_t) {
        lastWindowCheckTasks.removeValue(forKey: pid)?.cancel()
        pidsWithObservedWindows.remove(pid)
        guard let entry = axObservers.removeValue(forKey: pid) else { return }
        AXObserverRemoveNotification(entry.observer, entry.appElement, kAXUIElementDestroyedNotification as CFString)
        AXObserverRemoveNotification(entry.observer, entry.appElement, kAXWindowCreatedNotification as CFString)
        let source = AXObserverGetRunLoopSource(entry.observer)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
    }

    private func removeAllAXObservers() {
        for pid in Array(axObservers.keys) {
            detachAXObserver(for: pid)
        }
    }

    private func handleObservedWindowEvent(pid: pid_t, notification: String) {
        if notification == (kAXWindowCreatedNotification as String) {
            pidsWithObservedWindows.insert(pid)
            lastWindowCheckTasks.removeValue(forKey: pid)?.cancel()
            return
        }

        guard pidsWithObservedWindows.contains(pid) else { return }
        lastWindowCheckTasks[pid]?.cancel()
        lastWindowCheckTasks[pid] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled, let self else { return }
            guard let app = NSRunningApplication(processIdentifier: pid),
                  !app.isTerminated,
                  !app.isHidden,
                  let bid = app.bundleIdentifier,
                  self.config.quitOnLastWindowBundleIDs.contains(bid) else {
                return
            }

            let count = await withCheckedContinuation { continuation in
                self.axQueue.async {
                    continuation.resume(returning: Self.standardWindowCount(for: pid))
                }
            }
            guard !Task.isCancelled else { return }
            if count == 0 {
                _ = app.terminate()
            }
        }
    }

    private nonisolated static func standardWindowCount(for pid: pid_t) -> Int {
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.2)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &ref) == .success,
              let windows = ref as? [AXUIElement] else {
            return 0
        }
        var count = 0
        for win in windows {
            var roleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(win, kAXRoleAttribute as CFString, &roleRef) == .success,
               let role = roleRef as? String, role != (kAXWindowRole as String) {
                continue
            }
            var subroleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(win, kAXSubroleAttribute as CFString, &subroleRef) == .success,
               let subrole = subroleRef as? String,
               subrole != (kAXStandardWindowSubrole as String) && subrole != (kAXDialogSubrole as String) {
                continue
            }
            count += 1
        }
        return count
    }

    // MARK: - 4. Non-Destructive Hide Desktop Icons

    public func toggleHideDesktopIcons() {
        let next = !isDesktopIconsHidden
        applyDesktopIconOverlay(hidden: next)
        if let store = moduleContext?.configStore {
            var updated = config
            updated.hideDesktopIcons = next
            config = updated
            store.encodeModuleConfig(updated, moduleID: id)
        }
        HUDController.shared.show(
            symbol: next ? "desktopcomputer" : "menubar.dock.rectangle",
            title: next ? "Desktop Icons Hidden" : "Desktop Icons Shown",
            duration: 0.9
        )
    }

    private func applyDesktopIconOverlay(hidden: Bool) {
        isDesktopIconsHidden = hidden
        if hidden {
            rebuildDesktopIconOverlays()
        } else {
            removeDesktopIconOverlays()
        }
    }

    private func rebuildDesktopIconOverlays() {
        removeDesktopIconOverlays()
        let level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)

        for screen in NSScreen.screens {
            let window = NSWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.level = level
            window.isOpaque = true
            window.hasShadow = false
            window.isReleasedWhenClosed = false
            window.ignoresMouseEvents = false
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            window.setFrame(screen.frame, display: false)

            let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.wantsLayer = true
            view.layer?.masksToBounds = true

            if let wallpaperURL = NSWorkspace.shared.desktopImageURL(for: screen),
               let image = NSImage(contentsOf: wallpaperURL),
               let cgImg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                view.layer?.contents = cgImg
                view.layer?.contentsGravity = .resizeAspectFill
            } else if let fillColor = NSWorkspace.shared.desktopImageOptions(for: screen)?[.fillColor] as? NSColor {
                view.layer?.backgroundColor = fillColor.cgColor
            } else {
                view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            }

            window.contentView = view
            window.orderFrontRegardless()
            desktopCoverWindows.append(window)
        }
    }

    private func removeDesktopIconOverlays() {
        for win in desktopCoverWindows {
            win.orderOut(nil)
            win.close()
        }
        desktopCoverWindows.removeAll()
    }

    // MARK: - 5. Clean Keyboard & Media Lock

    public func toggleCleanLock() {
        if isCleanLockActive {
            deactivateCleanLock(showHUD: true)
        } else {
            activateCleanLock()
        }
    }

    public func activateCleanLock() {
        guard let context = moduleContext else { return }
        guard context.permissionCenter.accessibilityGranted else {
            context.permissionCenter.request(.accessibility)
            HUDController.shared.show(
                symbol: "hand.raised",
                title: "Accessibility Required",
                subtitle: "Grant access to lock keyboard",
                duration: 1.5
            )
            return
        }

        isCleanLockActive = true
        cleanLockSecondsRemaining = Self.cleanLockSafetySeconds
        tapState.withLock { state in
            state.cleanLockActive = true
            state.escHoldActive = false
            state.escHoldSession &+= 1
        }

        context.eventTap.setKeyHandler(id: "\(id).cleanLock", priority: 5) { [weak self] type, keyCode, _, _ in
            guard let self else { return .passThrough }
            return self.handleCleanLockKey(type: type, keyCode: keyCode)
        }
        context.eventTap.setMediaKeyHandler(id: "\(id).cleanLockMedia", priority: 5) { [weak self] _, _, _ in
            guard let self else { return .passThrough }
            let active = self.tapState.withLock { $0.cleanLockActive }
            return active ? .swallow : .passThrough
        }

        HUDController.shared.show(
            symbol: "keyboard.badge.ellipsis",
            title: "Keyboard Locked",
            subtitle: "Hold Esc for 1.5s to unlock",
            duration: 2.0
        )

        cleanLockSafetyTask?.cancel()
        cleanLockSafetyTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled && self.cleanLockSecondsRemaining > 0 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self.cleanLockSecondsRemaining -= 1
            }
            if !Task.isCancelled && self.isCleanLockActive {
                self.deactivateCleanLock(showHUD: true)
            }
        }
    }

    public func deactivateCleanLock(showHUD: Bool) {
        let wasActive = isCleanLockActive
        isCleanLockActive = false
        cleanLockSecondsRemaining = 0
        escUnlockTask?.cancel()
        escUnlockTask = nil
        cleanLockSafetyTask?.cancel()
        cleanLockSafetyTask = nil

        tapState.withLock { state in
            state.cleanLockActive = false
            state.escHoldActive = false
            state.escHoldSession &+= 1
        }

        moduleContext?.eventTap.setKeyHandler(id: "\(id).cleanLock", handler: nil)
        moduleContext?.eventTap.setMediaKeyHandler(id: "\(id).cleanLockMedia", handler: nil)

        if wasActive && showHUD {
            HUDController.shared.show(
                symbol: "lock.open.fill",
                title: "Keyboard Unlocked",
                duration: 1.0
            )
        }
    }

    private nonisolated func handleCleanLockKey(type: CGEventType, keyCode: UInt32) -> EventTapDecision {
        let isActive = tapState.withLock { $0.cleanLockActive }
        guard isActive else { return .passThrough }

        if keyCode == UInt32(kVK_Escape) {
            if type == .keyDown {
                let startSession: UInt64? = tapState.withLock { state in
                    guard !state.escHoldActive else { return nil }
                    state.escHoldActive = true
                    state.escHoldSession &+= 1
                    return state.escHoldSession
                }
                if let session = startSession {
                    Task { @MainActor [weak self] in
                        self?.beginEscUnlockHold(session: session)
                    }
                }
            } else if type == .keyUp {
                let cancelled = tapState.withLock { state -> Bool in
                    guard state.escHoldActive else { return false }
                    state.escHoldActive = false
                    state.escHoldSession &+= 1
                    return true
                }
                if cancelled {
                    Task { @MainActor [weak self] in
                        self?.escUnlockTask?.cancel()
                        self?.escUnlockTask = nil
                    }
                }
            }
        }

        return .swallow
    }

    private func beginEscUnlockHold(session: UInt64) {
        escUnlockTask?.cancel()
        let start = CFAbsoluteTimeGetCurrent()
        let required = Self.escUnlockHoldSeconds
        escUnlockTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let elapsed = CFAbsoluteTimeGetCurrent() - start
                let progress = min(1.0, elapsed / required)
                HUDController.shared.show(
                    symbol: "lock.open",
                    title: "Hold Esc to Unlock",
                    value: progress,
                    duration: 0.35
                )
                if progress >= 1.0 {
                    let stillValid = self.tapState.withLock { $0.cleanLockActive && $0.escHoldActive && $0.escHoldSession == session }
                    if stillValid {
                        self.deactivateCleanLock(showHUD: true)
                    }
                    return
                }
                try? await Task.sleep(for: .milliseconds(45))
            }
        }
    }

    // MARK: - 6. Control Center Instant Utilities (Eject External Disks & Empty Trash)

    public func ejectExternalDisks() {
        let keys: [URLResourceKey] = [
            .volumeIsRemovableKey,
            .volumeIsEjectableKey,
            .volumeIsInternalKey,
            .volumeIsLocalKey,
            .volumeLocalizedNameKey
        ]
        let volumes = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) ?? []

        let ejectable = volumes.filter { url in
            guard url.path != "/",
                  let vals = try? url.resourceValues(forKeys: Set(keys)) else {
                return false
            }
            let isRemovable = vals.volumeIsRemovable ?? false
            let isEjectable = vals.volumeIsEjectable ?? false
            let isExternal = vals.volumeIsInternal == false
            return isRemovable || isEjectable || isExternal
        }

        guard !ejectable.isEmpty else {
            HUDController.shared.show(symbol: "eject", title: "No External Disks", duration: 1.0)
            return
        }

        var ejectedCount = 0
        for url in ejectable {
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: url)
                ejectedCount += 1
            } catch {
                // Busy volume skipped cleanly
            }
        }

        let title = ejectedCount > 0
            ? "Ejected \(ejectedCount) Disk\(ejectedCount == 1 ? "" : "s")"
            : "Disk Busy"
        let subtitle = ejectedCount < ejectable.count
            ? "\(ejectable.count - ejectedCount) could not be ejected"
            : nil
        HUDController.shared.show(symbol: "eject.fill", title: title, subtitle: subtitle, duration: 1.2)
    }

    public func emptyTrash() {
        let fm = FileManager.default
        guard let trashURL = fm.urls(for: .trashDirectory, in: .userDomainMask).first else {
            return
        }
        let items = (try? fm.contentsOfDirectory(at: trashURL, includingPropertiesForKeys: nil)) ?? []
        guard !items.isEmpty else {
            HUDController.shared.show(symbol: "trash", title: "Trash Is Empty", duration: 1.0)
            return
        }

        var removed = 0
        for item in items {
            do {
                try fm.removeItem(at: item)
                removed += 1
            } catch {
                // Skip protected items cleanly
            }
        }
        HUDController.shared.show(
            symbol: "trash.fill",
            title: "Emptied Trash",
            subtitle: "Removed \(removed) item\(removed == 1 ? "" : "s")",
            duration: 1.2
        )
    }

    // MARK: - Synthetic Key Helper

    private nonisolated static func postSyntheticKey(keyCode: CGKeyCode, flags: CGEventFlags) {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false) else {
            return
        }
        down.flags = flags
        up.flags = flags
        down.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
        up.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)
    }

    // MARK: - Views

    public func makeSettingsView(context: ModuleContext) -> AnyView {
        AnyView(MacOSTweaksSettingsView(module: self, context: context))
    }

    public func makeControlCenterSection(context: ModuleContext) -> AnyView? {
        AnyView(MacOSTweaksControlCenterView(module: self))
    }
}

private struct MacOSTweaksControlCenterView: View {
    let module: MacOSTweaksModule
    @State private var confirmEmptyTrash = false
    @State private var confirmResetTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                tileButton(
                    symbol: module.isDesktopIconsHidden ? "eye.slash.fill" : "desktopcomputer",
                    title: module.isDesktopIconsHidden ? "Desktop Hidden" : "Hide Desktop",
                    isActive: module.isDesktopIconsHidden
                ) {
                    module.toggleHideDesktopIcons()
                }

                tileButton(
                    symbol: module.isCleanLockActive ? "lock.fill" : "keyboard",
                    title: module.isCleanLockActive ? "Locked (\(module.cleanLockSecondsRemaining)s)" : "Clean Lock",
                    isActive: module.isCleanLockActive
                ) {
                    module.toggleCleanLock()
                }
            }

            HStack(spacing: 8) {
                tileButton(
                    symbol: "eject.fill",
                    title: "Eject Disks",
                    isActive: false
                ) {
                    module.ejectExternalDisks()
                }

                tileButton(
                    symbol: confirmEmptyTrash ? "exclamationmark.trash.fill" : "trash",
                    title: confirmEmptyTrash ? "Confirm Empty?" : "Empty Trash",
                    isActive: confirmEmptyTrash,
                    tint: confirmEmptyTrash ? .red : .accentColor
                ) {
                    if confirmEmptyTrash {
                        confirmResetTask?.cancel()
                        confirmEmptyTrash = false
                        module.emptyTrash()
                    } else {
                        confirmEmptyTrash = true
                        confirmResetTask?.cancel()
                        confirmResetTask = Task { @MainActor in
                            try? await Task.sleep(for: .seconds(4))
                            guard !Task.isCancelled else { return }
                            confirmEmptyTrash = false
                        }
                    }
                }
            }
        }
        .onDisappear {
            confirmResetTask?.cancel()
            confirmEmptyTrash = false
        }
    }

    private func tileButton(
        symbol: String,
        title: String,
        isActive: Bool,
        tint: Color = .accentColor,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isActive ? Color.white : Color.primary)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .foregroundStyle(isActive ? Color.white : Color.primary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isActive ? tint : Color(nsColor: .quaternaryLabelColor).opacity(0.28))
            )
        }
        .buttonStyle(.plain)
    }
}

private struct MacOSTweaksSettingsView: View {
    let module: MacOSTweaksModule
    let context: ModuleContext

    private var config: MacOSTweaksConfig {
        context.configStore.decodeModuleConfig(
            MacOSTweaksConfig.self,
            moduleID: RigModuleID.macosTweaks,
            default: .defaultValue
        )
    }

    private func updateConfig(_ mutate: (inout MacOSTweaksConfig) -> Void) {
        var copy = config
        mutate(&copy)
        context.configStore.encodeModuleConfig(copy, moduleID: RigModuleID.macosTweaks)
    }

    private var runningApps: [(bundleID: String, name: String)] {
        let existing = Set(config.quitOnLastWindowBundleIDs)
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular,
                  let bid = app.bundleIdentifier,
                  bid != Bundle.main.bundleIdentifier,
                  bid != "com.apple.finder",
                  !existing.contains(bid),
                  seen.insert(bid).inserted else {
                return nil
            }
            return (bid, app.localizedName ?? bid)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !context.permissionCenter.accessibilityGranted {
                GroupedSection {
                    SettingsRow(
                        "Accessibility enables keyboard & Finder tweaks",
                        subtitle: "Desktop Hide, Eject Disks, and Empty Trash work without permissions."
                    ) {
                        Button("Grant Accessibility") {
                            context.permissionCenter.request(.accessibility)
                        }
                    }
                }
            }

            GroupedSection("Cmd+Q Guard") {
                SettingsRow(
                    "Prevent accidental app quits (⌘Q)",
                    subtitle: "Requires holding or double-tapping ⌘Q before quitting the active app."
                ) {
                    Toggle("", isOn: Binding(
                        get: { config.cmdQGuardEnabled },
                        set: { v in updateConfig { $0.cmdQGuardEnabled = v } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                if config.cmdQGuardEnabled {
                    InsetDivider()
                    SettingsRow("Confirmation mode") {
                        Picker("", selection: Binding(
                            get: { config.cmdQGuardMode },
                            set: { v in updateConfig { $0.cmdQGuardMode = v } }
                        )) {
                            ForEach(CmdQGuardMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 210)
                    }

                    if config.cmdQGuardMode == .hold {
                        InsetDivider()
                        SettingsRow("Hold duration") {
                            HStack(spacing: 10) {
                                Slider(
                                    value: Binding(
                                        get: { config.cmdQHoldDuration },
                                        set: { v in updateConfig { $0.cmdQHoldDuration = (v * 10).rounded() / 10 } }
                                    ),
                                    in: 0.5...1.5,
                                    step: 0.1
                                )
                                .frame(width: 120)
                                Text(String(format: "%.1fs", config.cmdQHoldDuration))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 36, alignment: .trailing)
                            }
                        }
                    }
                }
            }

            GroupedSection("Finder Power Tweaks") {
                SettingsRow(
                    "Cut & Move files (⌘X then ⌘V)",
                    subtitle: "Uses Finder's native Move on ⌘V with full Undo and conflict dialog support."
                ) {
                    Toggle("", isOn: Binding(
                        get: { config.finderCutMoveEnabled },
                        set: { v in updateConfig { $0.finderCutMoveEnabled = v } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                InsetDivider()
                SettingsRow(
                    "Return opens selected item",
                    subtitle: "Opens files and folders on Return instead of renaming (skipped while editing text)."
                ) {
                    Toggle("", isOn: Binding(
                        get: { config.finderReturnOpensEnabled },
                        set: { v in updateConfig { $0.finderReturnOpensEnabled = v } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                InsetDivider()
                SettingsRow(
                    "Delete moves selected item to Trash",
                    subtitle: "Maps bare Delete (⌫) to ⌘⌫ when not renaming or searching."
                ) {
                    Toggle("", isOn: Binding(
                        get: { config.finderDeleteToTrashEnabled },
                        set: { v in updateConfig { $0.finderDeleteToTrashEnabled = v } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                InsetDivider()
                SettingsRow(
                    "Copy POSIX path (⌘⇧C)",
                    subtitle: "Copies the full pathname of selected items to the clipboard."
                ) {
                    Toggle("", isOn: Binding(
                        get: { config.finderCopyPathEnabled },
                        set: { v in updateConfig { $0.finderCopyPathEnabled = v } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }

            GroupedSection("Dock & Window Tweaks") {
                SettingsRow(
                    "Hide All Other Apps",
                    subtitle: "Focuses only the active app (similar to Option-clicking an active Dock icon)."
                ) {
                    HStack(spacing: 8) {
                        KeycapRecorder(
                            spec: Binding(
                                get: { context.configStore.hotkey(for: MacOSTweaksModule.hideOthersActionID) },
                                set: { context.hotkeyRegistry.updateShortcut($0, for: MacOSTweaksModule.hideOthersActionID) }
                            ),
                            host: context.host,
                            conflictText: context.hotkeyRegistry.conflictDescription(for: MacOSTweaksModule.hideOthersActionID)
                        )
                        Button("Run") {
                            module.hideOtherApps()
                        }
                    }
                }
                InsetDivider()
                SettingsRow(
                    "Quit app when last window closes",
                    subtitle: "Opt-in per app. Automatically terminates listed apps after their last standard window closes."
                ) {
                    Menu("Add Running App") {
                        if runningApps.isEmpty {
                            Text("No eligible apps")
                        } else {
                            ForEach(runningApps, id: \.bundleID) { app in
                                Button(app.name) {
                                    updateConfig {
                                        if !$0.quitOnLastWindowBundleIDs.contains(app.bundleID) {
                                            $0.quitOnLastWindowBundleIDs.append(app.bundleID)
                                            $0.quitOnLastWindowBundleIDs.sort()
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .frame(width: 140)
                }

                ForEach(config.quitOnLastWindowBundleIDs, id: \.self) { bundleID in
                    InsetDivider()
                    SettingsRow(bundleID) {
                        Button("Remove") {
                            updateConfig { $0.quitOnLastWindowBundleIDs.removeAll { $0 == bundleID } }
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                    }
                }
            }

            GroupedSection("Desktop & Keyboard Utilities") {
                SettingsRow(
                    "Hide Desktop Icons (Non-Destructive)",
                    subtitle: "Covers desktop icons with a wallpaper-matched overlay without restarting Finder."
                ) {
                    HStack(spacing: 10) {
                        KeycapRecorder(
                            spec: Binding(
                                get: { context.configStore.hotkey(for: MacOSTweaksModule.hideDesktopActionID) },
                                set: { context.hotkeyRegistry.updateShortcut($0, for: MacOSTweaksModule.hideDesktopActionID) }
                            ),
                            host: context.host,
                            conflictText: context.hotkeyRegistry.conflictDescription(for: MacOSTweaksModule.hideDesktopActionID)
                        )
                        Toggle("", isOn: Binding(
                            get: { module.isDesktopIconsHidden },
                            set: { _ in module.toggleHideDesktopIcons() }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                }
                InsetDivider()
                SettingsRow(
                    "Clean Keyboard & Media Lock",
                    subtitle: "Blocks all keyboard and media keys for safe cleaning. Hold Esc for 1.5s to unlock."
                ) {
                    HStack(spacing: 10) {
                        KeycapRecorder(
                            spec: Binding(
                                get: { context.configStore.hotkey(for: MacOSTweaksModule.cleanLockActionID) },
                                set: { context.hotkeyRegistry.updateShortcut($0, for: MacOSTweaksModule.cleanLockActionID) }
                            ),
                            host: context.host,
                            conflictText: context.hotkeyRegistry.conflictDescription(for: MacOSTweaksModule.cleanLockActionID)
                        )
                        Button(module.isCleanLockActive ? "Unlock" : "Lock Now") {
                            module.toggleCleanLock()
                        }
                    }
                }
            }
        }
    }
}
