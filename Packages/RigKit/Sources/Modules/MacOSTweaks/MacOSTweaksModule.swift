import AppKit
@preconcurrency import ApplicationServices
@preconcurrency import Carbon
import CoreGraphics
import DiskArbitration
import ImageIO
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
        case .hold: return String(localized: "Hold ⌘Q")
        case .doubleTap: return String(localized: "Press ⌘Q twice")
        }
    }
}

struct MacOSTweaksConfig: ModuleConfig {
    var cmdQGuardEnabled = true
    var cmdQGuardMode: CmdQGuardMode = .hold
    var cmdQHoldDuration: Double = 0.8
    var finderCutMoveEnabled = true
    var finderReturnOpensEnabled = false
    var finderDeleteToTrashEnabled = false
    var finderCopyPathEnabled = false
    var quitOnLastWindowBundleIDs: [String] = []
    var hideDesktopIcons = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cmdQGuardEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .cmdQGuardEnabled)) ?? true
        cmdQGuardMode = (try? c.decodeIfPresent(CmdQGuardMode.self, forKey: .cmdQGuardMode)) ?? .hold
        cmdQHoldDuration = (try? c.decodeIfPresent(Double.self, forKey: .cmdQHoldDuration)) ?? 0.8
        finderCutMoveEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .finderCutMoveEnabled)) ?? true
        finderReturnOpensEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .finderReturnOpensEnabled)) ?? false
        finderDeleteToTrashEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .finderDeleteToTrashEnabled)) ?? false
        finderCopyPathEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .finderCopyPathEnabled)) ?? false
        quitOnLastWindowBundleIDs = (try? c.decodeIfPresent([String].self, forKey: .quitOnLastWindowBundleIDs)) ?? []
        hideDesktopIcons = (try? c.decodeIfPresent(Bool.self, forKey: .hideDesktopIcons)) ?? false
    }

    func sanitized() -> MacOSTweaksConfig {
        var copy = self
        copy.cmdQHoldDuration = cmdQHoldDuration.clamped(to: 0.5...1.5, nanDefault: 0.8)
        var seen = Set<String>()
        copy.quitOnLastWindowBundleIDs = quitOnLastWindowBundleIDs.filter { !$0.isEmpty && seen.insert($0).inserted }
        return copy
    }

    var finderSettings: FinderTweakSettings {
        FinderTweakSettings(
            cutMove: finderCutMoveEnabled,
            returnOpens: finderReturnOpensEnabled,
            deleteToTrash: finderDeleteToTrashEnabled,
            copyPath: finderCopyPathEnabled
        )
    }
}

/// What the tap handlers read (§4): a snapshot behind a lock, written from the main actor
/// and the AX queue, never computed on the tap thread.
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

    var finder = FinderTweakSettings()
    var finderEdit: FinderEditState = .unknown
    var pendingFinderCut: Bool = false

    var cleanLockActive: Bool = false
    var escHoldActive: Bool = false
    var escHoldSession: UInt64 = 0
}

/// A decoded wallpaper, shared between the work queue and the main actor. CGImage is
/// immutable.
private struct DecodedWallpaper: @unchecked Sendable {
    let image: CGImage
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
        summary: "Cut files in Finder, hide desktop icons, prevent accidental quits",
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
    private static let finderBundleID = "com.apple.finder"

    private let tapState = OSAllocatedUnfairLock(initialState: TweaksTapState())

    @ObservationIgnored private var rt: ModuleRuntime?
    @ObservationIgnored private var config = MacOSTweaksConfig()
    @ObservationIgnored private var axTrusted = false

    @ObservationIgnored private var cmdQHoldTask: RuntimeHandle?
    @ObservationIgnored private var pendingFinderCutChangeCount: Int?

    @ObservationIgnored private var desktopCoverWindows: [(screen: NSScreen, window: NSWindow, wallpaper: URL?)] = []
    /// Decoded wallpapers by file and size, so a Space change or a screen change does not
    /// decode again (M10). Cleared when the covers go away.
    @ObservationIgnored private var wallpaperCache: [String: DecodedWallpaper] = [:]
    @ObservationIgnored private var wallpaperCacheOrder: [String] = []
    private static let wallpaperCacheLimit = 4

    @ObservationIgnored private var escUnlockTask: RuntimeHandle?
    @ObservationIgnored private var cleanLockSafetyTask: RuntimeHandle?

    @ObservationIgnored private var windowObservations: [pid_t: AXObservation] = [:]
    @ObservationIgnored private var pidsWithObservedWindows: Set<pid_t> = []
    @ObservationIgnored private var lastWindowChecks: [pid_t: RuntimeHandle] = [:]
    /// Bumped when a window appears, so a pending last-window check sees it.
    @ObservationIgnored private var windowEpoch: [pid_t: Int] = [:]

    @ObservationIgnored private var finderObservation: AXObservation?
    @ObservationIgnored private var finderObservedPID: pid_t = 0
    @ObservationIgnored private var finderEditEpoch = 0
    @ObservationIgnored private var finderRefreshInFlight = false
    @ObservationIgnored private var finderRefreshAgain = false

    @ObservationIgnored private var inputRegistrations: [String: InputRegistration] = [:]

    public init() {}

    public func start(_ rt: ModuleRuntime) async throws {
        self.rt = rt
        config = rt.config.load()
        applyConfigToTapState()
        axTrusted = RigAXIsTrustedForAllApplications()
        syncFrontmostAppSnapshot()
        rt.onClose { [weak self] in self?.tearDown() }
        installWorkspaceObservers(rt)
        bindHotkeys(rt)
        reconcileAccessibilityFeatures()
        applyDesktopIconOverlay(hidden: config.hideDesktopIcons)
    }

    public func configDidChange(_ rt: ModuleRuntime) async {
        guard rt === self.rt else { return }
        config = rt.config.load()
        applyConfigToTapState()
        axTrusted = RigAXIsTrustedForAllApplications()
        reconcileAccessibilityFeatures()
        if config.hideDesktopIcons != isDesktopIconsHidden {
            applyDesktopIconOverlay(hidden: config.hideDesktopIcons)
        }
    }

    /// Releases what this generation made outside the runtime: the keyboard lock, the
    /// desktop covers and the snapshot the tap handlers read. Safe to call twice.
    private func tearDown() {
        deactivateCleanLock(showHUD: false)
        cmdQHoldTask?.cancel()
        cmdQHoldTask = nil
        removeEventTapHandlers()
        removeDesktopIconOverlays()
        removeAllWindowObservers()
        stopFinderFocusTracking()
        pendingFinderCutChangeCount = nil
        tapState.withLock { state in
            state.pendingFinderCut = false
            state.cmdQHoldActive = false
            state.cmdQHoldSession &+= 1
        }
        rt = nil
    }

    private func applyConfigToTapState() {
        let cfg = config
        tapState.withLock { state in
            state.cmdQEnabled = cfg.cmdQGuardEnabled
            state.cmdQMode = cfg.cmdQGuardMode
            state.cmdQHoldDuration = cfg.cmdQHoldDuration
            state.finder = cfg.finderSettings
        }
    }

    /// Changes stored settings from the current stored copy, so a change made meanwhile in
    /// the settings window is kept.
    private func updateStoredConfig(_ mutate: (inout MacOSTweaksConfig) -> Void) {
        guard let rt else { return }
        var stored: MacOSTweaksConfig = rt.config.load()
        mutate(&stored)
        mutate(&config)
        rt.config.save(stored)
    }

    private func bindHotkeys(_ rt: ModuleRuntime) {
        rt.hotkeys.bind(Self.hideDesktopActionID) { [weak self] in
            self?.toggleHideDesktopIcons()
        }
        rt.hotkeys.bind(Self.cleanLockActionID) { [weak self] in
            self?.toggleCleanLock()
        }
        rt.hotkeys.bind(Self.hideOthersActionID) { [weak self] in
            self?.hideOtherApps()
        }
    }

    /// Key handlers stay registered without Accessibility: the InputRouter keeps them and
    /// starts the lane once the permission arrives (§4, K2). AX observers need the
    /// permission now, so they follow `axTrusted`.
    private func reconcileAccessibilityFeatures() {
        if config.cmdQGuardEnabled {
            setKeyHandler("cmdQGuard", priority: 50) { [weak self] type, keyCode, flags, event in
                guard let self else { return .passThrough }
                return self.handleCmdQGuardEvent(type: type, keyCode: keyCode, flags: flags, event: event)
            }
        } else {
            setKeyHandler("cmdQGuard", nil)
        }

        if config.finderSettings.anyEnabled {
            setKeyHandler("finderTweaks", priority: 60) { [weak self] type, keyCode, flags, event in
                guard let self else { return .passThrough }
                return self.handleFinderTweaksEvent(type: type, keyCode: keyCode, flags: flags, event: event)
            }
        } else {
            setKeyHandler("finderTweaks", nil)
        }

        reconcileFinderFocusTracking()
        reconcileQuitOnLastWindowObservers()
    }

    private func accessibilityMayHaveChanged() {
        let trusted = RigAXIsTrustedForAllApplications()
        guard trusted != axTrusted else { return }
        axTrusted = trusted
        rt?.log.info("accessibility \(trusted ? "granted" : "revoked", privacy: .public); updating observers")
        reconcileAccessibilityFeatures()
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
        guard let handler, let rt else { return }
        inputRegistrations[label] = rt.input.key(label, priority: priority, onReset: { [weak self] _ in
            self?.resetTransientInputState()
        }, handler)
    }

    private func setMediaHandler(_ label: String, priority: Int = 100, _ handler: MediaKeyHandler?) {
        inputRegistrations.removeValue(forKey: label)?.cancel()
        guard let handler, let rt else { return }
        inputRegistrations[label] = rt.input.media(label, priority: priority, onReset: { [weak self] _ in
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
        let appName = front.localizedName ?? String(localized: "App")
        tapState.withLock { state in
            state.frontmostPID = pid
            state.frontmostBundleID = bundle
            state.frontmostAppName = appName
        }
    }

    private static func app(from note: Notification) -> NSRunningApplication? {
        note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    }

    private func installWorkspaceObservers(_ rt: ModuleRuntime) {
        rt.observe(.workspace, NSWorkspace.didActivateApplicationNotification, "tweaks.appActivated") { [weak self] note in
            guard let self, let app = Self.app(from: note) else { return }
            if let cutCount = self.pendingFinderCutChangeCount,
               NSPasteboard.general.changeCount != cutCount {
                self.pendingFinderCutChangeCount = nil
                self.tapState.withLock { $0.pendingFinderCut = false }
            }
            let pid = app.processIdentifier
            let bundle = app.bundleIdentifier ?? ""
            let name = app.localizedName ?? String(localized: "App")
            self.tapState.withLock { state in
                state.frontmostPID = pid
                state.frontmostBundleID = bundle
                state.frontmostAppName = name
            }
            if bundle == Self.finderBundleID {
                self.refreshFinderEditState()
            }
            if pid == getpid() {
                // The user may be back from granting Accessibility in System Settings.
                self.accessibilityMayHaveChanged()
            }
        }

        rt.observe(.workspace, NSWorkspace.didLaunchApplicationNotification, "tweaks.appLaunched") { [weak self] note in
            guard let self, let app = Self.app(from: note) else { return }
            if app.bundleIdentifier == Self.finderBundleID {
                self.reconcileFinderFocusTracking()
            }
            self.handleAppLaunched(pid: app.processIdentifier, bundleID: app.bundleIdentifier ?? "")
        }

        rt.observe(.workspace, NSWorkspace.didTerminateApplicationNotification, "tweaks.appTerminated") { [weak self] note in
            guard let self, let app = Self.app(from: note) else { return }
            self.detachWindowObserver(for: app.processIdentifier)
            if app.processIdentifier == self.finderObservedPID {
                self.stopFinderFocusTracking()
            }
        }

        rt.observe(.default, NSApplication.didChangeScreenParametersNotification, "tweaks.screensChanged") { [weak self] _ in
            guard let self, self.isDesktopIconsHidden else { return }
            self.rebuildDesktopIconOverlays()
        }

        // Each Space can have its own wallpaper. The covers already join every Space, so
        // a Space change only swaps a picture, from the cache when it can (M10).
        rt.observe(.workspace, NSWorkspace.activeSpaceDidChangeNotification, "tweaks.spaceChanged") { [weak self] _ in
            guard let self, self.isDesktopIconsHidden else { return }
            self.refreshDesktopCoverImages()
        }

        // Posted when any app's Accessibility access changes.
        rt.observe(.distributed, Notification.Name("com.apple.accessibility.api"), "tweaks.accessibilityChanged") { [weak self] _ in
            self?.rt?.after(.milliseconds(300), "tweaks.accessibilityRecheck") { [weak self] in
                self?.accessibilityMayHaveChanged()
            }
        }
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
        guard let rt else {
            // Stopped since the key went down; nothing may quit now.
            tapState.withLock { state in
                if state.cmdQHoldSession == session { state.cmdQHoldActive = false }
            }
            return
        }
        let start = CFAbsoluteTimeGetCurrent()
        cmdQHoldTask = rt.task("tweaks.cmdQHold") { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let elapsed = CFAbsoluteTimeGetCurrent() - start
                let progress = min(1.0, elapsed / max(0.2, duration))
                HUDController.shared.show(
                    symbol: "power",
                    title: "Hold ⌘Q to Quit",
                    value: progress,
                    subtitle: .verbatim(appName),
                    duration: 0.35
                )
                if progress >= 1.0 {
                    let stillMatches = self.tapState.withLock { state -> Bool in
                        guard state.cmdQHoldActive && state.cmdQHoldSession == session else { return false }
                        state.cmdQHoldActive = false
                        return true
                    }
                    if stillMatches {
                        // The user held ⌘Q on this app for the whole duration.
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
        let finderIsFrontmost = state.frontmostBundleID == "com.apple.finder"
        let action = FinderKeyRemap.action(
            keyCode: keyCode,
            flags: flags,
            finderIsFrontmost: finderIsFrontmost,
            edit: state.finderEdit,
            settings: state.finder,
            pendingCut: state.pendingFinderCut
        )
        if finderIsFrontmost && action == .passThrough {
            // Typing may have started a rename without a focus notification; check again
            // before the next key, on the AX queue.
            Task { @MainActor [weak self] in self?.refreshFinderEditState() }
        }

        switch action {
        case .passThrough:
            return .passThrough

        case .cancelPendingCut:
            tapState.withLock { $0.pendingFinderCut = false }
            return .passThrough

        case .cut:
            tapState.withLock { $0.pendingFinderCut = true }
            Self.postSyntheticKey(keyCode: CGKeyCode(kVK_ANSI_C), flags: .maskCommand)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(70))
                self?.recordFinderCutPasteboard()
            }
            return .swallow

        case .pasteMove:
            tapState.withLock { $0.pendingFinderCut = false }
            event.flags = flags.union(.maskAlternate)
            Task { @MainActor [weak self] in
                self?.pendingFinderCutChangeCount = nil
                HUDController.shared.show(symbol: "folder.badge.plus", title: "Moved Items", duration: 0.9)
            }
            return .passThrough

        case .open:
            Self.postSyntheticKey(keyCode: CGKeyCode(kVK_ANSI_O), flags: .maskCommand)
            return .swallow

        case .moveToTrash:
            event.flags = flags.union(.maskCommand)
            return .passThrough

        case .copyPath:
            event.flags = flags.subtracting(.maskShift).union(.maskAlternate)
            Task { @MainActor in
                HUDController.shared.show(symbol: "doc.on.clipboard", title: "Copied Path", duration: 0.9)
            }
            return .passThrough
        }
    }

    private func recordFinderCutPasteboard() {
        guard rt != nil else { return }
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
            title: "Cut \(count) items",
            subtitle: "Press ⌘V to move",
            duration: 1.1
        )
    }

    // MARK: Finder edit state (M8)

    private static func runningFinder() -> NSRunningApplication? {
        RunningApps.byPID().values.first { $0.bundleIdentifier == finderBundleID && !$0.isTerminated }
    }

    private func setFinderEditState(_ value: FinderEditState) {
        tapState.withLock { $0.finderEdit = value }
    }

    /// Watches which element has focus in Finder, so the remaps know whether a key is text.
    private func reconcileFinderFocusTracking() {
        guard let rt, axTrusted, config.finderSettings.anyEnabled, let finder = Self.runningFinder() else {
            stopFinderFocusTracking()
            return
        }
        let pid = finder.processIdentifier
        guard finderObservation == nil || finderObservedPID != pid else { return }
        stopFinderFocusTracking()
        finderObservedPID = pid
        finderObservation = rt.ax.observe(
            pid: pid,
            notifications: [kAXFocusedUIElementChangedNotification as String]
        ) { [weak self] _, _ in
            // On the AX observer thread: until the new focus is read, nothing is remapped.
            self?.tapState.withLock { $0.finderEdit = .unknown }
            Task { @MainActor [weak self] in self?.refreshFinderEditState() }
        }
        refreshFinderEditState()
    }

    private func stopFinderFocusTracking() {
        finderObservation?.cancel()
        finderObservation = nil
        finderObservedPID = 0
        finderEditEpoch += 1
        setFinderEditState(.unknown)
    }

    /// Reads Finder's focused element on the AX queue. One read runs at a time; requests
    /// that arrive meanwhile run once more after it.
    private func refreshFinderEditState() {
        guard let rt, finderObservation != nil, finderObservedPID > 0 else { return }
        guard !finderRefreshInFlight else {
            finderRefreshAgain = true
            return
        }
        finderRefreshInFlight = true
        finderRefreshAgain = false
        let pid = finderObservedPID
        let epoch = finderEditEpoch
        rt.task("tweaks.finderFocus") { [weak self] in
            let state = await rt.ax.perform { session -> FinderEditState in
                switch session.element(session.application(pid), kAXFocusedUIElementAttribute) {
                case .failed(let error):
                    return FinderEditState(focusError: error, role: nil)
                case .value(let focused):
                    return FinderEditState(focusError: nil, role: session.string(focused, kAXRoleAttribute))
                }
            }
            guard let self else { return }
            self.finderRefreshInFlight = false
            if epoch == self.finderEditEpoch {
                self.setFinderEditState(state)
            }
            if self.finderRefreshAgain {
                self.refreshFinderEditState()
            }
        }
    }

    public func hideOtherApps() {
        NSWorkspace.shared.hideOtherApplications()
        HUDController.shared.show(symbol: "eye.slash", title: "Other Apps Hidden", duration: 0.85)
    }

    // MARK: Quit when the last window closes (M1, M7)

    private func handleAppLaunched(pid: pid_t, bundleID: String) {
        guard axTrusted, config.quitOnLastWindowBundleIDs.contains(bundleID) else {
            return
        }
        attachWindowObserver(for: pid)
    }

    private func reconcileQuitOnLastWindowObservers() {
        guard axTrusted, !config.quitOnLastWindowBundleIDs.isEmpty else {
            removeAllWindowObservers()
            return
        }
        let desiredSet = Set(config.quitOnLastWindowBundleIDs)
        let desiredPIDs = Set(RunningApps.byPID().compactMap { pid, app -> pid_t? in
            guard !app.isTerminated, let bid = app.bundleIdentifier, desiredSet.contains(bid) else { return nil }
            return pid
        })

        for existingPID in Array(windowObservations.keys) where !desiredPIDs.contains(existingPID) {
            detachWindowObserver(for: existingPID)
        }
        for pid in desiredPIDs where windowObservations[pid] == nil {
            attachWindowObserver(for: pid)
        }
    }

    /// The observer is added on the module's AX thread with a short timeout, and retried
    /// while a just-launched app is not ready yet (M7).
    private func attachWindowObserver(for pid: pid_t) {
        guard let rt, windowObservations[pid] == nil else { return }
        windowObservations[pid] = rt.ax.observe(
            pid: pid,
            notifications: [kAXUIElementDestroyedNotification as String, kAXWindowCreatedNotification as String]
        ) { [weak self] _, notification in
            Task { @MainActor [weak self] in
                self?.handleObservedWindowEvent(pid: pid, notification: notification)
            }
        }

        rt.task("tweaks.initialWindows") { [weak self] in
            let evidence = await rt.ax.perform { session in LastWindowPolicy.gather(pid: pid, session: session) }
            guard let self, self.windowObservations[pid] != nil else { return }
            if (evidence.accessibilityWindows ?? 0) > 0 {
                self.pidsWithObservedWindows.insert(pid)
            }
        }
    }

    private func detachWindowObserver(for pid: pid_t) {
        lastWindowChecks.removeValue(forKey: pid)?.cancel()
        pidsWithObservedWindows.remove(pid)
        windowEpoch.removeValue(forKey: pid)
        windowObservations.removeValue(forKey: pid)?.cancel()
    }

    private func removeAllWindowObservers() {
        for pid in Array(windowObservations.keys) {
            detachWindowObserver(for: pid)
        }
        for check in lastWindowChecks.values {
            check.cancel()
        }
        lastWindowChecks.removeAll()
    }

    private func handleObservedWindowEvent(pid: pid_t, notification: String) {
        guard let rt, windowObservations[pid] != nil else { return }
        if notification == (kAXWindowCreatedNotification as String) {
            pidsWithObservedWindows.insert(pid)
            windowEpoch[pid, default: 0] += 1
            lastWindowChecks.removeValue(forKey: pid)?.cancel()
            return
        }

        guard pidsWithObservedWindows.contains(pid) else { return }
        lastWindowChecks[pid]?.cancel()
        lastWindowChecks[pid] = rt.after(.milliseconds(320), "tweaks.lastWindowCheck") { [weak self] in
            self?.checkLastWindow(pid: pid)
        }
    }

    /// Quits the app only on positive evidence that no window is left anywhere (§8).
    private func checkLastWindow(pid: pid_t) {
        lastWindowChecks.removeValue(forKey: pid)
        guard let rt,
              let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated, !app.isHidden,
              let bid = app.bundleIdentifier,
              config.quitOnLastWindowBundleIDs.contains(bid) else {
            return
        }
        let epoch = windowEpoch[pid, default: 0]
        rt.task("tweaks.lastWindowCheck") { [weak self] in
            let evidence = await rt.ax.perform { session in LastWindowPolicy.gather(pid: pid, session: session) }
            guard let self, !Task.isCancelled,
                  self.windowObservations[pid] != nil,
                  self.windowEpoch[pid, default: 0] == epoch,
                  !app.isTerminated,
                  self.config.quitOnLastWindowBundleIDs.contains(bid) else { return }
            guard LastWindowPolicy.shouldQuit(evidence) else {
                if evidence.accessibilityWindows == nil {
                    rt.log.info("kept \(bid, privacy: .public) running: Accessibility did not answer")
                }
                return
            }
            rt.log.info("quitting \(bid, privacy: .public): its last window closed")
            _ = app.terminate()
        }
    }

    // MARK: Desktop icons (M10)

    public func toggleHideDesktopIcons() {
        let next = !isDesktopIconsHidden
        applyDesktopIconOverlay(hidden: next)
        updateStoredConfig { $0.hideDesktopIcons = next }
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
        for cover in desktopCoverWindows {
            cover.window.orderOut(nil)
            cover.window.close()
        }
        desktopCoverWindows.removeAll()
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
            view.layer?.contentsGravity = .resizeAspectFill
            window.contentView = view
            window.orderFrontRegardless()
            desktopCoverWindows.append((screen, window, nil))
        }
        refreshDesktopCoverImages()
    }

    /// Shows each screen's current wallpaper on its cover. A cached picture appears at
    /// once; a new one is decoded on the work queue, scaled to the screen (M10).
    private func refreshDesktopCoverImages() {
        for index in desktopCoverWindows.indices {
            let cover = desktopCoverWindows[index]
            let url = NSWorkspace.shared.desktopImageURL(for: cover.screen)
            guard url != cover.wallpaper || cover.window.contentView?.layer?.contents == nil else { continue }
            desktopCoverWindows[index].wallpaper = url
            let layer = cover.window.contentView?.layer
            let fill = (NSWorkspace.shared.desktopImageOptions(for: cover.screen)?[.fillColor] as? NSColor)?.cgColor
                ?? NSColor.windowBackgroundColor.cgColor
            guard let url, let rt else {
                layer?.contents = nil
                layer?.backgroundColor = fill
                continue
            }
            let maxPixels = Int(
                clamping: max(cover.screen.frame.width, cover.screen.frame.height) * cover.screen.backingScaleFactor,
                in: 256...16_384,
                nanDefault: 4096
            )
            let key = "\(url.path)@\(maxPixels)"
            if let cached = wallpaperCache[key] {
                layer?.contents = cached.image
                continue
            }
            layer?.contents = nil
            layer?.backgroundColor = fill
            let window = cover.window
            rt.task("tweaks.wallpaper") { [weak self] in
                let decoded = try? await rt.blocking("tweaks.wallpaperDecode", timeout: .seconds(10), coalesce: false) {
                    Self.decodeWallpaper(url, maxPixels: maxPixels)
                }
                guard let self, let decoded = decoded ?? nil else { return }
                self.storeWallpaper(decoded, key: key)
                guard let cover = self.desktopCoverWindows.first(where: { $0.window === window }),
                      cover.wallpaper == url else { return }
                window.contentView?.layer?.contents = decoded.image
            }
        }
    }

    private func storeWallpaper(_ wallpaper: DecodedWallpaper, key: String) {
        wallpaperCache[key] = wallpaper
        wallpaperCacheOrder.removeAll { $0 == key }
        wallpaperCacheOrder.append(key)
        while wallpaperCacheOrder.count > Self.wallpaperCacheLimit {
            wallpaperCache.removeValue(forKey: wallpaperCacheOrder.removeFirst())
        }
    }

    private nonisolated static func decodeWallpaper(_ url: URL, maxPixels: Int) -> DecodedWallpaper? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return DecodedWallpaper(image: image)
    }

    private func removeDesktopIconOverlays() {
        for cover in desktopCoverWindows {
            cover.window.orderOut(nil)
            cover.window.close()
        }
        desktopCoverWindows.removeAll()
        wallpaperCache.removeAll()
        wallpaperCacheOrder.removeAll()
    }

    // MARK: Keyboard lock

    public func toggleCleanLock() {
        if isCleanLockActive {
            deactivateCleanLock(showHUD: true)
        } else {
            activateCleanLock()
        }
    }

    public func activateCleanLock() {
        guard let rt else { return }
        guard RigAXIsTrustedForAllApplications() else {
            RigAXPromptForAllApplications()
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
            NoticeController.shared.show(
                symbol: "hand.raised",
                title: "Needs Accessibility access",
                detail: "Rig needs it to lock the keyboard."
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
        cleanLockSafetyTask = rt.every(.seconds(1), "tweaks.cleanLockCountdown", pauseWhileAsleep: false) { [weak self] in
            guard let self, self.isCleanLockActive else { return }
            self.cleanLockSecondsRemaining -= 1
            if self.cleanLockSecondsRemaining <= 0 {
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
        guard let rt else { return }
        let start = CFAbsoluteTimeGetCurrent()
        let required = Self.escUnlockHoldSeconds
        escUnlockTask = rt.task("tweaks.escUnlock") { [weak self] in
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

    // MARK: Eject (M3)

    public func ejectExternalDisks() {
        guard let rt else { return }
        rt.task("tweaks.eject") { [weak self] in
            let volumes: [VolumeCandidate]
            do {
                volumes = try await rt.blocking("tweaks.listVolumes", timeout: .seconds(5)) { Self.mountedVolumes() }
            } catch {
                NoticeController.shared.show(title: "Couldn’t List Disks")
                return
            }
            let targets = EjectPlan.targets(volumes)
            guard !targets.isEmpty else {
                HUDController.shared.show(symbol: "eject", title: "No Disks to Eject", duration: 1.0)
                return
            }
            HUDController.shared.show(
                symbol: "eject",
                title: "Ejecting \(targets.count) Disks…",
                duration: 1.0
            )

            let ejected = await withTaskGroup(of: Bool.self) { group -> Int in
                for target in targets {
                    let url = target.url
                    group.addTask {
                        do {
                            try await withTimeout(.seconds(30)) {
                                try await FileManager.default.unmountVolume(at: url, options: [.allPartitionsAndEjectDisk])
                            }
                            return true
                        } catch {
                            return false
                        }
                    }
                }
                var count = 0
                for await success in group where success {
                    count += 1
                }
                return count
            }
            if ejected < targets.count {
                rt.log.info("eject: \(targets.count - ejected) of \(targets.count) disk(s) could not be ejected")
            }

            if ejected < targets.count {
                NoticeController.shared.show(
                    title: "\(targets.count - ejected) Disks Not Ejected",
                    detail: "An app may be using them. Close it and try again.",
                    action: .init("Try Again") { [weak self] in self?.ejectExternalDisks() }
                )
            } else {
                HUDController.shared.show(symbol: "eject.fill", title: "Ejected \(ejected) Disks")
            }
        }
    }

    /// Mounted volumes with what DiskArbitration says about their disks. Work queue only.
    private nonisolated static func mountedVolumes() -> [VolumeCandidate] {
        let keys: [URLResourceKey] = [
            .volumeIsRemovableKey,
            .volumeIsEjectableKey,
            .volumeIsLocalKey,
            .volumeIsRootFileSystemKey,
            .volumeLocalizedNameKey
        ]
        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) ?? []
        let session = DASessionCreate(kCFAllocatorDefault)
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            var isDiskImage: Bool?
            var wholeDisk: String?
            if let session, let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL) {
                let description = DADiskCopyDescription(disk) as? [String: Any]
                isDiskImage = EjectPlan.isDiskImage(
                    model: description?[kDADiskDescriptionDeviceModelKey as String] as? String,
                    deviceProtocol: description?[kDADiskDescriptionDeviceProtocolKey as String] as? String
                )
                if let whole = DADiskCopyWholeDisk(disk),
                   let wholeDescription = DADiskCopyDescription(whole) as? [String: Any] {
                    wholeDisk = wholeDescription[kDADiskDescriptionMediaBSDNameKey as String] as? String
                }
            }
            return VolumeCandidate(
                url: url,
                name: values.volumeLocalizedName ?? url.lastPathComponent,
                isRootFileSystem: values.volumeIsRootFileSystem ?? (url.path == "/"),
                isEjectable: values.volumeIsEjectable ?? false,
                isRemovable: values.volumeIsRemovable ?? false,
                isLocal: values.volumeIsLocal ?? false,
                isDiskImage: isDiskImage,
                wholeDisk: wholeDisk
            )
        }
    }

    // MARK: Empty Trash (M2)

    public func emptyTrash() {
        guard let rt else { return }
        guard let trashURL = FileManager.default.urls(for: .trashDirectory, in: .userDomainMask).first else {
            return
        }
        rt.task("tweaks.emptyTrash") {
            let result: TrashEmptyResult
            do {
                result = try await rt.blocking("tweaks.emptyTrash", timeout: .seconds(300)) {
                    TrashEmptier.empty(trashURL)
                }
            } catch {
                HUDController.shared.show(symbol: "trash", title: "Still Emptying the Trash", duration: 1.4)
                return
            }
            switch result {
            case .unreadable:
                rt.log.error("empty trash: the Trash could not be read")
                let permissions = rt.context.permissionCenter
                NoticeController.shared.show(
                    title: "Couldn’t Read the Trash",
                    detail: "Rig needs Full Disk Access.",
                    action: .init("Open System Settings…") { permissions.request(.fullDiskAccess) }
                )
            case .alreadyEmpty:
                HUDController.shared.show(symbol: "trash", title: "Trash Empty", duration: 1.0)
            case .emptied(let removed, let failed):
                if failed > 0 {
                    rt.log.error("empty trash: \(failed) item(s) could not be removed")
                }
                if failed > 0 {
                    NoticeController.shared.show(
                        title: "Couldn’t Empty the Whole Trash",
                        detail: "\(failed) items could not be removed."
                    )
                } else {
                    HUDController.shared.show(symbol: "trash.fill", title: "Trash Emptied", subtitle: "\(removed) items")
                }
            }
        }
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
    let context: ModuleSettingsContext

    private var config: MacOSTweaksConfig {
        context.configStore.moduleConfig(MacOSTweaksConfig.self, moduleID: RigModuleID.macosTweaks)
    }

    private func updateConfig(_ mutate: (inout MacOSTweaksConfig) -> Void) {
        var copy = config
        mutate(&copy)
        context.configStore.setModuleConfig(copy, moduleID: RigModuleID.macosTweaks)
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
