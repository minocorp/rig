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
        case .doubleTap: return "Press ⌘Q twice"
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
        finderCopyPathEnabled: false,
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
        finderCopyPathEnabled: Bool = false,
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
        self.finderCopyPathEnabled = try c.decodeIfPresent(Bool.self, forKey: .finderCopyPathEnabled) ?? false
        self.quitOnLastWindowBundleIDs = try c.decodeIfPresent([String].self, forKey: .quitOnLastWindowBundleIDs) ?? []
        self.hideDesktopIcons = try c.decodeIfPresent(Bool.self, forKey: .hideDesktopIcons) ?? false
    }
}

private struct TweaksTapState: Sendable {
    var frontmostPID: pid_t = 0
    var frontmostBundleID: String = ""
    var frontmostAppName: String = ""
    var ownPID: pid_t = getpid()

    var cmdQEnabled: Bool = true
    var cmdQMode: CmdQGuardMode = .hold
    var cmdQHoldDuration: Double = 0.8
    var cmdQHoldActive: Bool = false
    var cmdQHoldSession: UInt64 = 0
    var cmdQLastTapTime: CFAbsoluteTime = 0
    var cmdQLastTapPID: pid_t = 0

    var finderCutMove: Bool = true
    var finderReturnOpens: Bool = false
    var finderDeleteToTrash: Bool = false
    var finderCopyPath: Bool = false
    var pendingFinderCut: Bool = false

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

    public static let descriptor = ModuleDescriptor(
        id: RigModuleID.macosTweaks,
        name: "Tweaks",
        symbolName: "wand.and.stars",
        optionalPermissions: [.accessibility],
        inputLanes: [.keyboard, .media],
        supportsControlCenter: true
    )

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
                actionTitle: "Toggle desktop icons",
                usesCarbonEngine: true
            ),
            HotkeyDescriptor(
                id: Self.cleanLockActionID,
                moduleID: id,
                moduleName: name,
                actionTitle: "Lock keyboard",
                usesCarbonEngine: true
            ),
            HotkeyDescriptor(
                id: Self.hideOthersActionID,
                moduleID: id,
                moduleName: name,
                actionTitle: "Hide other apps",
                usesCarbonEngine: true
            )
        ]
    }

    public private(set) var isDesktopIconsHidden: Bool = false
    public private(set) var isCleanLockActive: Bool = false
    public private(set) var cleanLockSecondsRemaining: Int = 0

    private nonisolated static let syntheticEventTag: Int64 = 0x52494754
    private nonisolated static let cleanLockSafetySeconds: Int = 120
    private nonisolated static let escUnlockHoldSeconds: Double = 1.5

    private let tapState = OSAllocatedUnfairLock(initialState: TweaksTapState())
    private let axQueue = DispatchQueue(label: RigQueueLabel.module(RigModuleID.macosTweaks, "ax"), qos: .userInitiated)

    private var config: MacOSTweaksConfig = .defaultValue
    private weak var moduleContext: ModuleContext?

    private var cmdQHoldTask: Task<Void, Never>?

    private var pendingFinderCutChangeCount: Int?

    private var desktopCoverWindows: [NSWindow] = []
    private var screenParamsObserver: NSObjectProtocol?
    private var spaceChangeObserver: NSObjectProtocol?

    private var escUnlockTask: Task<Void, Never>?
    private var cleanLockSafetyTask: Task<Void, Never>?

    private var activateObserver: NSObjectProtocol?
    private var launchObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?
    private var axObservers: [pid_t: AXWindowObserverEntry] = [:]
    private var pidsWithObservedWindows: Set<pid_t> = []
    private var lastWindowCheckTasks: [pid_t: Task<Void, Never>] = [:]
    private var runtime: ModuleRuntime?
    private var inputRegistrations: [String: InputRegistration] = [:]

    public init() {}

    public func start(_ rt: ModuleRuntime) async throws {
        let context = rt.context
        moduleContext = context
        runtime = rt
        loadConfig(from: context.configStore)
        syncFrontmostAppSnapshot()
        installWorkspaceObservers()
        bindHotkeys(context: context)
        reconcileAccessibilityFeatures(context: context)
        applyDesktopIconOverlay(hidden: config.hideDesktopIcons)
    }

    public func willStop(_ rt: ModuleRuntime) async {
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
        runtime = nil
    }

    public func configDidChange(_ rt: ModuleRuntime) async {
        let context = rt.context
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
            setKeyHandler("cmdQGuard", priority: 50) { [weak self] type, keyCode, flags, event in
                guard let self else { return .passThrough }
                return self.handleCmdQGuardEvent(type: type, keyCode: keyCode, flags: flags, event: event)
            }
        } else {
            setKeyHandler("cmdQGuard", nil)
        }

        let needFinder = config.finderCutMoveEnabled
            || config.finderReturnOpensEnabled
            || config.finderDeleteToTrashEnabled
            || config.finderCopyPathEnabled
        if needFinder {
            setKeyHandler("finderTweaks", priority: 60) { [weak self] type, keyCode, flags, event in
                guard let self else { return .passThrough }
                return self.handleFinderTweaksEvent(type: type, keyCode: keyCode, flags: flags, event: event)
            }
        } else {
            setKeyHandler("finderTweaks", nil)
        }

        reconcileQuitOnLastWindowObservers()
    }

    private func removeEventTapHandlers() {
        for registration in inputRegistrations.values {
            registration.cancel()
        }
        inputRegistrations.removeAll()
    }

    /// Replaces (or with nil removes) one keyboard handler on the InputRouter.
    private func setKeyHandler(_ label: String, priority: Int = 100, _ handler: KeyHandler?) {
        inputRegistrations.removeValue(forKey: label)?.cancel()
        guard let handler, let runtime else { return }
        inputRegistrations[label] = runtime.input.key(label, priority: priority, onReset: { [weak self] _ in
            self?.resetTransientInputState()
        }, handler)
    }

    private func setMediaHandler(_ label: String, priority: Int = 100, _ handler: MediaKeyHandler?) {
        inputRegistrations.removeValue(forKey: label)?.cancel()
        guard let handler, let runtime else { return }
        inputRegistrations[label] = runtime.input.media(label, priority: priority, onReset: { [weak self] _ in
            self?.resetTransientInputState()
        }, handler)
    }

    /// The lane was reset: a key-up may have been lost, so pending holds must not fire (§4).
    private nonisolated func resetTransientInputState() {
        tapState.withLock { state in
            state.cmdQHoldActive = false
            state.cmdQHoldSession &+= 1
            state.escHoldActive = false
            state.escHoldSession &+= 1
        }
    }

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

    private nonisolated func handleCmdQGuardEvent(
        type: CGEventType,
        keyCode: UInt32,
        flags: CGEventFlags,
        event: CGEvent
    ) -> InputDecision {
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

    private nonisolated func handleFinderTweaksEvent(
        type: CGEventType,
        keyCode: UInt32,
        flags: CGEventFlags,
        event: CGEvent
    ) -> InputDecision {
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventTag {
            return .passThrough
        }
        guard type == .keyDown else { return .passThrough }

        let state = tapState.withLock { $0 }
        let modMask: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        let mods = flags.intersection(modMask)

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

    public func hideOtherApps() {
        NSWorkspace.shared.hideOtherApplications()
        HUDController.shared.show(symbol: "eye.slash", title: "Other Apps Hidden", duration: 0.85)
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

        setKeyHandler("cleanLock", priority: 5) { [weak self] type, keyCode, _, _ in
            guard let self else { return .passThrough }
            return self.handleCleanLockKey(type: type, keyCode: keyCode)
        }
        setMediaHandler("cleanLockMedia", priority: 5) { [weak self] _, _, _ in
            guard let self else { return .passThrough }
            let active = self.tapState.withLock { $0.cleanLockActive }
            return active ? .swallow : .passThrough
        }

        HUDController.shared.show(
            symbol: "keyboard.badge.ellipsis",
            title: "Keyboard Locked",
            subtitle: "Hold Esc to unlock",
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

        setKeyHandler("cleanLock", nil)
        setMediaHandler("cleanLockMedia", nil)

        if wasActive && showHUD {
            HUDController.shared.show(
                symbol: "lock.open.fill",
                title: "Keyboard Unlocked",
                duration: 1.0
            )
        }
    }

    private nonisolated func handleCleanLockKey(type: CGEventType, keyCode: UInt32) -> InputDecision {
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
            HUDController.shared.show(symbol: "eject", title: "No Disks to Eject", duration: 1.0)
            return
        }

        var ejectedCount = 0
        for url in ejectable {
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: url)
                ejectedCount += 1
            } catch {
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
            HUDController.shared.show(symbol: "trash", title: "Trash Empty", duration: 1.0)
            return
        }

        var removed = 0
        for item in items {
            do {
                try fm.removeItem(at: item)
                removed += 1
            } catch {
            }
        }
        HUDController.shared.show(
            symbol: "trash.fill",
            title: "Trash Emptied",
            subtitle: "\(removed) item\(removed == 1 ? "" : "s")",
            duration: 1.2
        )
    }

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

    public func makeSettingsView(_ context: ModuleSettingsContext) -> AnyView {
        AnyView(MacOSTweaksSettingsView(context: context))
    }

    public func makeControls(_ context: ModuleSettingsContext) -> [ControlCenterItem] {
        [
            ControlCenterItem(id: "macosTweaks.desktop") { DesktopTile(module: self) },
            ControlCenterItem(id: "macosTweaks.utilities", width: .full) { UtilitiesCard(module: self) }
        ]
    }
}

private struct DesktopTile: View {
    let module: MacOSTweaksModule

    var body: some View {
        ControlTile(
            "Desktop",
            status: module.isDesktopIconsHidden ? "Icons hidden" : "Icons shown",
            symbolName: "menubar.dock.rectangle",
            isOn: module.isDesktopIconsHidden,
            action: { module.toggleHideDesktopIcons() }
        )
    }
}

private struct UtilitiesCard: View {
    let module: MacOSTweaksModule
    @State private var confirmingEmptyTrash = false
    @State private var confirmResetTask: Task<Void, Never>?

    var body: some View {
        ControlCard {
            HStack {
                ControlActionButton("Lock Keys", symbolName: "keyboard") {
                    module.toggleCleanLock()
                }
                ControlActionButton("Eject", symbolName: "eject.fill") {
                    module.ejectExternalDisks()
                }
                ControlActionButton(
                    confirmingEmptyTrash ? "Empty Now?" : "Empty Trash",
                    symbolName: confirmingEmptyTrash ? "exclamationmark.triangle.fill" : "trash"
                ) {
                    if confirmingEmptyTrash {
                        resetConfirmation()
                        module.emptyTrash()
                    } else {
                        confirmingEmptyTrash = true
                        confirmResetTask = Task {
                            try? await Task.sleep(for: .seconds(4))
                            guard !Task.isCancelled else { return }
                            confirmingEmptyTrash = false
                        }
                    }
                }
            }
        }
        .onDisappear(perform: resetConfirmation)
    }

    private func resetConfirmation() {
        confirmResetTask?.cancel()
        confirmResetTask = nil
        confirmingEmptyTrash = false
    }
}

private struct MacOSTweaksSettingsView: View {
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

    private func binding(_ keyPath: WritableKeyPath<MacOSTweaksConfig, Bool>) -> Binding<Bool> {
        Binding(
            get: { config[keyPath: keyPath] },
            set: { value in updateConfig { $0[keyPath: keyPath] = value } }
        )
    }

    private var quitProtection: Binding<CmdQGuardMode?> {
        Binding(
            get: { config.cmdQGuardEnabled ? config.cmdQGuardMode : nil },
            set: { mode in
                updateConfig {
                    $0.cmdQGuardEnabled = mode != nil
                    if let mode { $0.cmdQGuardMode = mode }
                }
            }
        )
    }

    private var needsAccessibilityNotice: Bool {
        guard !context.permissionCenter.accessibilityGranted else { return false }
        return config.cmdQGuardEnabled
            || config.finderCutMoveEnabled
            || config.finderReturnOpensEnabled
            || config.finderDeleteToTrashEnabled
            || config.finderCopyPathEnabled
            || !config.quitOnLastWindowBundleIDs.isEmpty
    }

    var body: some View {
        if needsAccessibilityNotice {
            Section {
                PermissionNotice(.accessibility, center: context.permissionCenter)
            }
        }

        Section {
            Picker("Quit protection", selection: quitProtection) {
                Text("Off").tag(CmdQGuardMode?.none)
                ForEach(CmdQGuardMode.allCases) { mode in
                    Text(mode.title).tag(CmdQGuardMode?.some(mode))
                }
            }
        }

        Section("Finder") {
            SettingsToggle("Cut and paste files", isOn: binding(\.finderCutMoveEnabled))
            SettingsToggle("Open with Return", isOn: binding(\.finderReturnOpensEnabled))
            SettingsToggle("Delete with ⌫", isOn: binding(\.finderDeleteToTrashEnabled))
            SettingsToggle("Copy path with ⇧⌘C", isOn: binding(\.finderCopyPathEnabled))
        }

        Section("Quit apps when last window closes") {
            AppListEditor(
                config.quitOnLastWindowBundleIDs.map { AppReference(bundleID: $0) },
                onAdd: { app in
                    updateConfig {
                        $0.quitOnLastWindowBundleIDs.append(app.bundleID)
                        $0.quitOnLastWindowBundleIDs.sort()
                    }
                },
                onRemove: { app in
                    updateConfig { $0.quitOnLastWindowBundleIDs.removeAll { $0 == app.bundleID } }
                }
            )
        }

        Section {
            DisclosureGroup("Advanced") {
                LabeledContent("Hold ⌘Q duration") {
                    HStack {
                        Slider(
                            value: Binding(
                                get: { config.cmdQHoldDuration },
                                set: { value in updateConfig { $0.cmdQHoldDuration = (value * 10).rounded() / 10 } }
                            ),
                            in: 0.5...1.5,
                            step: 0.1
                        )
                        .frame(width: 120)
                        Text(String(format: "%.1fs", config.cmdQHoldDuration))
                            .monospacedDigit()
                            .frame(width: 36, alignment: .trailing)
                    }
                }
                .disabled(!config.cmdQGuardEnabled || config.cmdQGuardMode != .hold)
            }
        }
    }
}
