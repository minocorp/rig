import AppKit
@preconcurrency import Carbon
import CoreGraphics
import Observation
import SwiftUI
import CoreKit
import CoreUI
import PlatformCBridge
import os

public enum SideButtonNavStyle: String, Codable, CaseIterable, Sendable, Identifiable {
    case brackets = "brackets"
    case arrows = "arrows"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .brackets: return "⌘[ and ⌘]"
        case .arrows: return "⌘← and ⌘→"
        }
    }
}

public enum MiddleButtonMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case off = "off"
    case missionControl = "missionControl"
    case spacesGesture = "spacesGesture"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .off: return "Off"
        case .missionControl: return "Mission Control"
        case .spacesGesture: return "Mission Control and Spaces"
        }
    }
}

public enum InputSourceMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case off
    case remember
    case rules

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .off: return "Off"
        case .remember: return "Remember per app"
        case .rules: return "Use app rules"
        }
    }
}

public struct KeyboardInputSourceInfo: Identifiable, Hashable, Sendable {
    public let id: String
    public let localizedName: String
    public let shortLabel: String
}

private struct InputControlConfig: Codable, Equatable, Sendable {
    var reverseMouseScroll: Bool
    var scrollMultiplier: Double
    var smoothScroll: Bool
    var linearPointer: Bool
    var sideButtonNavigation: Bool
    var sideButtonStyle: SideButtonNavStyle
    var middleButtonMode: MiddleButtonMode
    var hyperkeyEnabled: Bool
    var hyperkeyTapEscape: Bool
    var inputSourceMode: InputSourceMode
    var showInputSourceHUD: Bool
    var appInputSourceRules: [String: String]

    static let defaultValue = InputControlConfig(
        reverseMouseScroll: true,
        scrollMultiplier: 1.0,
        smoothScroll: false,
        linearPointer: false,
        sideButtonNavigation: true,
        sideButtonStyle: .brackets,
        middleButtonMode: .off,
        hyperkeyEnabled: false,
        hyperkeyTapEscape: true,
        inputSourceMode: .remember,
        showInputSourceHUD: true,
        appInputSourceRules: [:]
    )

    init(
        reverseMouseScroll: Bool = true,
        scrollMultiplier: Double = 1.0,
        smoothScroll: Bool = false,
        linearPointer: Bool = false,
        sideButtonNavigation: Bool = true,
        sideButtonStyle: SideButtonNavStyle = .brackets,
        middleButtonMode: MiddleButtonMode = .off,
        hyperkeyEnabled: Bool = false,
        hyperkeyTapEscape: Bool = true,
        inputSourceMode: InputSourceMode = .remember,
        showInputSourceHUD: Bool = true,
        appInputSourceRules: [String: String] = [:]
    ) {
        self.reverseMouseScroll = reverseMouseScroll
        self.scrollMultiplier = scrollMultiplier
        self.smoothScroll = smoothScroll
        self.linearPointer = linearPointer
        self.sideButtonNavigation = sideButtonNavigation
        self.sideButtonStyle = sideButtonStyle
        self.middleButtonMode = middleButtonMode
        self.hyperkeyEnabled = hyperkeyEnabled
        self.hyperkeyTapEscape = hyperkeyTapEscape
        self.inputSourceMode = inputSourceMode
        self.showInputSourceHUD = showInputSourceHUD
        self.appInputSourceRules = appInputSourceRules
    }

    private enum LegacyCodingKeys: String, CodingKey {
        case inputSourceAutoSwitch
        case rememberPerAppInputSource
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.reverseMouseScroll = try c.decodeIfPresent(Bool.self, forKey: .reverseMouseScroll) ?? true
        self.scrollMultiplier = try c.decodeIfPresent(Double.self, forKey: .scrollMultiplier) ?? 1.0
        self.smoothScroll = try c.decodeIfPresent(Bool.self, forKey: .smoothScroll) ?? false
        self.linearPointer = try c.decodeIfPresent(Bool.self, forKey: .linearPointer) ?? false
        self.sideButtonNavigation = try c.decodeIfPresent(Bool.self, forKey: .sideButtonNavigation) ?? true
        self.sideButtonStyle = try c.decodeIfPresent(SideButtonNavStyle.self, forKey: .sideButtonStyle) ?? .brackets
        self.middleButtonMode = try c.decodeIfPresent(MiddleButtonMode.self, forKey: .middleButtonMode) ?? .off
        self.hyperkeyEnabled = try c.decodeIfPresent(Bool.self, forKey: .hyperkeyEnabled) ?? false
        self.hyperkeyTapEscape = try c.decodeIfPresent(Bool.self, forKey: .hyperkeyTapEscape) ?? true
        self.showInputSourceHUD = try c.decodeIfPresent(Bool.self, forKey: .showInputSourceHUD) ?? true
        self.appInputSourceRules = try c.decodeIfPresent([String: String].self, forKey: .appInputSourceRules) ?? [:]
        if let mode = try c.decodeIfPresent(InputSourceMode.self, forKey: .inputSourceMode) {
            self.inputSourceMode = mode
        } else {
            let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
            let autoSwitch = try legacy.decodeIfPresent(Bool.self, forKey: .inputSourceAutoSwitch) ?? true
            let remember = try legacy.decodeIfPresent(Bool.self, forKey: .rememberPerAppInputSource) ?? true
            if !autoSwitch {
                self.inputSourceMode = .off
            } else if !appInputSourceRules.isEmpty || !remember {
                self.inputSourceMode = .rules
            } else {
                self.inputSourceMode = .remember
            }
        }
    }
}

private struct PointerTapState: Sendable {
    var reverseMouseScroll: Bool = true
    var scrollMultiplier: Double = 1.0
    var smoothScroll: Bool = false
    var sideButtonNavigation: Bool = true
    var sideButtonStyle: SideButtonNavStyle = .brackets
    var middleButtonMode: MiddleButtonMode = .off

    var swallowedButtons: Set<Int64> = []
    var middleDownPoint: CGPoint? = nil
    var middleGestureFired: Bool = false
}

private struct HyperkeyTapState: Sendable {
    var enabled: Bool = false
    var tapEscape: Bool = true
    var hyperHeld: Bool = false
    var usedWithOtherKey: Bool = false
    var downTimestamp: CFAbsoluteTime = 0
}

private final class SmoothScrollAnimator: @unchecked Sendable {
    static let syntheticTag: Int64 = 0x52494753

    private struct State {
        var remainingX: Double = 0
        var remainingY: Double = 0
        var fracX: Double = 0
        var fracY: Double = 0
        var activeFlags: CGEventFlags = []
        var running: Bool = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let queue = DispatchQueue(label: RigQueueLabel.module(RigModuleID.input, "smooth-scroll"), qos: .userInteractive)
    private var timer: DispatchSourceTimer?

    func impulse(dx: Double, dy: Double, flags: CGEventFlags) {
        let needsStart: Bool = lock.withLock { state in
            if (state.remainingY > 0 && dy < 0) || (state.remainingY < 0 && dy > 0) {
                state.remainingY = 0
                state.fracY = 0
            }
            if (state.remainingX > 0 && dx < 0) || (state.remainingX < 0 && dx > 0) {
                state.remainingX = 0
                state.fracX = 0
            }
            state.remainingX = max(-2400, min(2400, state.remainingX + dx))
            state.remainingY = max(-2400, min(2400, state.remainingY + dy))
            state.activeFlags = flags
            if !state.running {
                state.running = true
                return true
            }
            return false
        }

        if needsStart {
            queue.async { [weak self] in
                self?.startTimerOnQueue()
            }
        }
    }

    func stop() {
        lock.withLock { state in
            state.remainingX = 0
            state.remainingY = 0
            state.fracX = 0
            state.fracY = 0
            state.running = false
        }
        queue.async { [weak self] in
            self?.stopTimerOnQueue()
        }
    }

    private func startTimerOnQueue() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        t.schedule(deadline: .now(), repeating: .microseconds(8333), leeway: .microseconds(500))
        t.setEventHandler { [weak self] in
            self?.tickOnQueue()
        }
        timer = t
        t.resume()
    }

    private func stopTimerOnQueue() {
        timer?.cancel()
        timer = nil
    }

    private func tickOnQueue() {
        let decay = 0.22
        let output: (stepX: Double, stepY: Double, wholeX: Int32, wholeY: Int32, flags: CGEventFlags, done: Bool) =
            lock.withLock { state in
                guard state.running else {
                    return (0, 0, 0, 0, [], true)
                }
                let stepX = state.remainingX * decay
                let stepY = state.remainingY * decay
                state.remainingX -= stepX
                state.remainingY -= stepY

                state.fracX += stepX
                state.fracY += stepY

                let wholeX = Int32(state.fracX.rounded(.towardZero))
                let wholeY = Int32(state.fracY.rounded(.towardZero))
                state.fracX -= Double(wholeX)
                state.fracY -= Double(wholeY)

                let done = abs(state.remainingX) < 0.25 && abs(state.remainingY) < 0.25
                if done {
                    state.remainingX = 0
                    state.remainingY = 0
                    state.fracX = 0
                    state.fracY = 0
                    state.running = false
                }
                return (stepX, stepY, wholeX, wholeY, state.activeFlags, done)
            }

        if output.wholeX != 0 || output.wholeY != 0 || abs(output.stepX) > 0.05 || abs(output.stepY) > 0.05 {
            if let ev = CGEvent(
                scrollWheelEvent2Source: nil,
                units: .pixel,
                wheelCount: 2,
                wheel1: output.wholeY,
                wheel2: output.wholeX,
                wheel3: 0
            ) {
                ev.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(output.wholeY))
                ev.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(output.wholeX))
                ev.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: output.stepY)
                ev.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: output.stepX)
                ev.setIntegerValueField(.eventSourceUserData, value: Self.syntheticTag)
                let relevantMods: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand]
                ev.flags = output.flags.intersection(relevantMods)
                ev.post(tap: .cgSessionEventTap)
            }
        }

        if output.done {
            stopTimerOnQueue()
        }
    }
}

@MainActor
@Observable
public final class InputControlModule: UtilityModule {
    public static let descriptor = ModuleDescriptor(
        id: RigModuleID.input,
        name: "Keyboard & Mouse",
        symbolName: "keyboard",
        requiredPermissions: [.accessibility],
        inputLanes: [.keyboard, .pointer],
        effects: [.hidKeyMapping, .pointerLinear]
    )

    private nonisolated static let syntheticEventTag: Int64 = SmoothScrollAnimator.syntheticTag

    public private(set) var availableInputSources: [KeyboardInputSourceInfo] = []

    private let pointerState = OSAllocatedUnfairLock(initialState: PointerTapState())
    private let hyperState = OSAllocatedUnfairLock(initialState: HyperkeyTapState())
    private let smoothAnimator = SmoothScrollAnimator()

    private var config: InputControlConfig = .defaultValue
    private var rememberedSourceByBundleID: [String: String] = [:]
    private var lastReportedInputSourceID: String?
    private var suppressNextHUDForAutoSwitch: Bool = false

    private var appActivateObserver: NSObjectProtocol?
    private var inputSourceChangedObserver: NSObjectProtocol?
    private var enabledSourcesChangedObserver: NSObjectProtocol?
    private weak var moduleContext: ModuleContext?
    private var runtime: ModuleRuntime?
    private var effectTask: Task<Void, Never>?

    public init() {
        self.availableInputSources = Self.fetchEnabledKeyboardInputSources()
    }

    public func start(_ rt: ModuleRuntime) async throws {
        let context = rt.context
        moduleContext = context
        runtime = rt
        refreshAvailableInputSources()
        lastReportedInputSourceID = Self.currentKeyboardInputSource()?.id
        applyConfiguration(from: context)
        installEventTapHandlers(rt)
        installInputSourceObservers()
        // Hold the effects before start returns, so the boot reconcile sees them claimed.
        await effectTask?.value
    }

    public func willStop(_ rt: ModuleRuntime) async {
        smoothAnimator.stop()
        removeInputSourceObservers()
        await effectTask?.value
        effectTask = nil
        runtime = nil
        // The runtime removes the input handlers and releases the Caps Lock mapping and the
        // pointer settings when it closes.
    }

    public func configDidChange(_ rt: ModuleRuntime) async {
        let context = rt.context
        applyConfiguration(from: context)
    }

    public func refreshAvailableInputSources() {
        availableInputSources = Self.fetchEnabledKeyboardInputSources()
    }

    private func applyConfiguration(from context: ModuleContext) {
        let cfg = context.configStore.decodeModuleConfig(
            InputControlConfig.self,
            moduleID: id,
            default: .defaultValue
        )
        config = cfg

        pointerState.withLock { state in
            state.reverseMouseScroll = cfg.reverseMouseScroll
            state.scrollMultiplier = max(0.5, min(3.0, cfg.scrollMultiplier))
            state.smoothScroll = cfg.smoothScroll
            state.sideButtonNavigation = cfg.sideButtonNavigation
            state.sideButtonStyle = cfg.sideButtonStyle
            state.middleButtonMode = cfg.middleButtonMode
        }

        if !cfg.smoothScroll {
            smoothAnimator.stop()
        }

        hyperState.withLock { state in
            state.enabled = cfg.hyperkeyEnabled
            state.tapEscape = cfg.hyperkeyTapEscape
            if !cfg.hyperkeyEnabled {
                state.hyperHeld = false
                state.usedWithOtherKey = false
            }
        }

        applyEffects(cfg)
    }

    /// Holds or releases the persistent effects through the journal (§5): only Rig's Caps
    /// Lock pair is added or removed and the user's other mappings stay (C4), the real state
    /// decides instead of a cached flag (C1), and pointer settings are restored only while
    /// they are still Rig's (C9). Changes run one after another.
    private func applyEffects(_ cfg: InputControlConfig) {
        guard let runtime else { return }
        let previous = effectTask
        effectTask = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, runtime.isOpen else { return }
            await self.setEffect(.hidKeyMapping(.capsLockToF18), held: cfg.hyperkeyEnabled, title: "Hyper key", runtime)
            await self.setEffect(.pointerLinear, held: cfg.linearPointer, title: "Linear pointer", runtime)
        }
    }

    private func setEffect(_ effect: SystemEffect, held: Bool, title: String, _ runtime: ModuleRuntime) async {
        let key = "effect.\(effect.kind.rawValue)"
        guard held else {
            await runtime.effects.release(effect)
            runtime.recover(key: key)
            return
        }
        do {
            try await runtime.effects.hold(effect)
            runtime.recover(key: key)
        } catch RuntimeError.closed {
            return
        } catch {
            runtime.degrade("\(title): \(error)", key: key)
        }
    }

    private func installEventTapHandlers(_ rt: ModuleRuntime) {
        rt.input.pointer("pointer", priority: 50, onReset: { [weak self] _ in
            self?.resetPointerState()
        }) { [weak self] type, event in
            guard let self else { return .passThrough }
            return self.handlePointerEvent(type: type, event: event)
        }

        rt.input.key("hyperkey", priority: 30, onReset: { [weak self] _ in
            self?.resetHyperState()
        }) { [weak self] type, keyCode, flags, event in
            guard let self else { return .passThrough }
            return self.handleHyperkeyEvent(type: type, keyCode: keyCode, flags: flags, event: event)
        }
    }

    /// Lane reset: a button-up may have been lost (§4).
    private nonisolated func resetPointerState() {
        pointerState.withLock { state in
            state.swallowedButtons.removeAll()
            state.middleDownPoint = nil
            state.middleGestureFired = false
        }
    }

    /// Lane reset: Caps Lock's key-up may have been lost, so Hyper must not stay held (C6).
    private nonisolated func resetHyperState() {
        hyperState.withLock { state in
            state.hyperHeld = false
            state.usedWithOtherKey = false
        }
    }

    private nonisolated func handlePointerEvent(type: CGEventType, event: CGEvent) -> InputDecision {
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventTag {
            return .passThrough
        }

        switch type {
        case .scrollWheel:
            return handleScrollWheel(event)
        case .otherMouseDown, .otherMouseDragged, .otherMouseUp:
            return handleOtherMouse(type: type, event: event)
        default:
            return .passThrough
        }
    }

    private nonisolated func handleScrollWheel(_ event: CGEvent) -> InputDecision {
        guard event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 else {
            return .passThrough
        }

        let cfg = pointerState.withLock { $0 }
        let sign: Double = cfg.reverseMouseScroll ? -1.0 : 1.0
        let mult = cfg.scrollMultiplier

        if cfg.smoothScroll {
            var dy = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
            if dy == 0 {
                dy = Double(event.getIntegerValueField(.scrollWheelEventDeltaAxis1))
            }
            var dx = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
            if dx == 0 {
                dx = Double(event.getIntegerValueField(.scrollWheelEventDeltaAxis2))
            }
            guard dx != 0 || dy != 0 else { return .passThrough }

            let pixelsPerNotch = 44.0
            smoothAnimator.impulse(
                dx: dx * sign * mult * pixelsPerNotch,
                dy: dy * sign * mult * pixelsPerNotch,
                flags: event.flags
            )
            return .swallow
        }

        guard cfg.reverseMouseScroll || abs(mult - 1.0) > 0.01 else {
            return .passThrough
        }

        let scale = sign * mult

        let fixedY = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        let pointY = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
        let intY = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)

        if fixedY != 0 {
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: fixedY * scale)
        }
        if pointY != 0 {
            event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64((Double(pointY) * scale).rounded()))
        }
        if intY != 0 {
            let scaled = (Double(intY) * scale).rounded()
            let nonZero = scaled == 0 ? (intY > 0 ? Int64(sign) : Int64(-sign)) : Int64(scaled)
            event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: nonZero)
        }

        let fixedX = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
        let pointX = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)
        let intX = event.getIntegerValueField(.scrollWheelEventDeltaAxis2)

        if fixedX != 0 {
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: fixedX * scale)
        }
        if pointX != 0 {
            event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64((Double(pointX) * scale).rounded()))
        }
        if intX != 0 {
            let scaled = (Double(intX) * scale).rounded()
            let nonZero = scaled == 0 ? (intX > 0 ? Int64(sign) : Int64(-sign)) : Int64(scaled)
            event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: nonZero)
        }

        return .passThrough
    }

    private nonisolated func handleOtherMouse(type: CGEventType, event: CGEvent) -> InputDecision {
        let button = event.getIntegerValueField(.mouseEventButtonNumber)

        if button == 3 || button == 4 {
            if type == .otherMouseDown {
                let (enabled, style) = pointerState.withLock { state -> (Bool, SideButtonNavStyle) in
                    guard state.sideButtonNavigation else { return (false, state.sideButtonStyle) }
                    state.swallowedButtons.insert(button)
                    return (true, state.sideButtonStyle)
                }
                guard enabled else { return .passThrough }

                let keyCode: CGKeyCode
                switch (style, button == 3) {
                case (.brackets, true): keyCode = CGKeyCode(kVK_ANSI_LeftBracket)
                case (.brackets, false): keyCode = CGKeyCode(kVK_ANSI_RightBracket)
                case (.arrows, true): keyCode = CGKeyCode(kVK_LeftArrow)
                case (.arrows, false): keyCode = CGKeyCode(kVK_RightArrow)
                }
                Self.postSyntheticKey(keyCode: keyCode, flags: .maskCommand)
                return .swallow
            }

            if type == .otherMouseUp {
                let wasSwallowed = pointerState.withLock { $0.swallowedButtons.remove(button) != nil }
                return wasSwallowed ? .swallow : .passThrough
            }
        }

        if button == 2 {
            let eventLocation = event.location
            switch type {
            case .otherMouseDown:
                let mode = pointerState.withLock { state -> MiddleButtonMode in
                    guard state.middleButtonMode != .off else { return .off }
                    state.swallowedButtons.insert(2)
                    state.middleDownPoint = eventLocation
                    state.middleGestureFired = false
                    return state.middleButtonMode
                }
                return mode == .off ? .passThrough : .swallow

            case .otherMouseDragged:
                let gestureKey: CGKeyCode? = pointerState.withLock { state in
                    guard state.middleButtonMode == .spacesGesture,
                          state.swallowedButtons.contains(2),
                          !state.middleGestureFired,
                          let start = state.middleDownPoint else {
                        return nil
                    }
                    let loc = eventLocation
                    let dx = loc.x - start.x
                    let dy = loc.y - start.y
                    let threshold: CGFloat = 52
                    if abs(dx) >= threshold || abs(dy) >= threshold {
                        state.middleGestureFired = true
                        if abs(dx) > abs(dy) {
                            return dx < 0 ? CGKeyCode(kVK_RightArrow) : CGKeyCode(kVK_LeftArrow)
                        } else {
                            return dy < 0 ? CGKeyCode(kVK_UpArrow) : CGKeyCode(kVK_DownArrow)
                        }
                    }
                    return nil
                }
                if let key = gestureKey {
                    Self.postSyntheticKey(keyCode: key, flags: .maskControl)
                }
                let captured = pointerState.withLock { $0.swallowedButtons.contains(2) }
                return captured ? .swallow : .passThrough

            case .otherMouseUp:
                let shouldTriggerMissionControl = pointerState.withLock { state -> (swallow: Bool, fireMC: Bool) in
                    guard state.swallowedButtons.remove(2) != nil else { return (false, false) }
                    let fire = !state.middleGestureFired && state.middleButtonMode != .off
                    state.middleDownPoint = nil
                    state.middleGestureFired = false
                    return (true, fire)
                }
                if shouldTriggerMissionControl.fireMC {
                    Self.postSyntheticKey(keyCode: CGKeyCode(kVK_UpArrow), flags: .maskControl)
                }
                return shouldTriggerMissionControl.swallow ? .swallow : .passThrough

            default:
                break
            }
        }

        return .passThrough
    }

    private nonisolated func handleHyperkeyEvent(
        type: CGEventType,
        keyCode: UInt32,
        flags: CGEventFlags,
        event: CGEvent
    ) -> InputDecision {
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventTag {
            return .passThrough
        }

        let hyperTriggerKey = UInt32(kVK_F18)
        let now = CFAbsoluteTimeGetCurrent()

        if keyCode == hyperTriggerKey {
            if type == .keyDown {
                let handled = hyperState.withLock { state -> Bool in
                    guard state.enabled else { return false }
                    if !state.hyperHeld {
                        state.hyperHeld = true
                        state.usedWithOtherKey = false
                        state.downTimestamp = now
                    }
                    return true
                }
                return handled ? .swallow : .passThrough
            }

            if type == .keyUp {
                let outcome = hyperState.withLock { state -> (handled: Bool, sendEscape: Bool) in
                    guard state.enabled else { return (false, false) }
                    let shouldEsc = state.hyperHeld
                        && !state.usedWithOtherKey
                        && state.tapEscape
                        && (now - state.downTimestamp) < 0.30
                    state.hyperHeld = false
                    state.usedWithOtherKey = false
                    return (true, shouldEsc)
                }
                if outcome.sendEscape {
                    Self.postSyntheticKey(keyCode: CGKeyCode(kVK_Escape), flags: [])
                }
                return outcome.handled ? .swallow : .passThrough
            }
        }

        if type == .keyDown || type == .keyUp {
            let isHyperHeld = hyperState.withLock { state -> Bool in
                guard state.enabled && state.hyperHeld else { return false }
                state.usedWithOtherKey = true
                return true
            }
            if isHyperHeld {
                let hyperFlags: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]
                event.flags = flags.union(hyperFlags)
            }
        }

        return .passThrough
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

    private func installInputSourceObservers() {
        removeInputSourceObservers()

        appActivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let bundleID = app.bundleIdentifier else {
                return
            }
            Task { @MainActor [weak self] in
                self?.handleAppActivated(bundleID: bundleID)
            }
        }

        let selectedName = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
        inputSourceChangedObserver = DistributedNotificationCenter.default().addObserver(
            forName: selectedName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSelectedInputSourceChanged()
            }
        }

        let enabledName = Notification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String)
        enabledSourcesChangedObserver = DistributedNotificationCenter.default().addObserver(
            forName: enabledName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshAvailableInputSources()
            }
        }
    }

    private func removeInputSourceObservers() {
        if let obs = appActivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            appActivateObserver = nil
        }
        if let obs = inputSourceChangedObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
            inputSourceChangedObserver = nil
        }
        if let obs = enabledSourcesChangedObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
            enabledSourcesChangedObserver = nil
        }
    }

    private func handleAppActivated(bundleID: String) {
        guard availableInputSources.count >= 2 else { return }

        let targetID: String?
        switch config.inputSourceMode {
        case .off: targetID = nil
        case .remember: targetID = rememberedSourceByBundleID[bundleID]
        case .rules: targetID = config.appInputSourceRules[bundleID]
        }

        guard let targetID,
              let current = Self.currentKeyboardInputSource(),
              current.id != targetID else {
            return
        }

        if Self.selectKeyboardInputSource(id: targetID) {
            lastReportedInputSourceID = targetID
            suppressNextHUDForAutoSwitch = true
            if config.showInputSourceHUD,
               let info = availableInputSources.first(where: { $0.id == targetID }) {
                HUDController.shared.show(
                    symbol: "globe",
                    title: info.shortLabel,
                    subtitle: info.localizedName,
                    duration: 0.85
                )
            }
        }
    }

    private func handleSelectedInputSourceChanged() {
        guard availableInputSources.count >= 2 else { return }
        guard let current = Self.currentKeyboardInputSource() else { return }

        if let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier {
            rememberedSourceByBundleID[frontBundle] = current.id
        }

        let wasAuto = suppressNextHUDForAutoSwitch
        suppressNextHUDForAutoSwitch = false

        guard current.id != lastReportedInputSourceID else { return }
        lastReportedInputSourceID = current.id

        if !wasAuto && config.showInputSourceHUD {
            HUDController.shared.show(
                symbol: "globe",
                title: current.shortLabel,
                subtitle: current.localizedName,
                duration: 0.85
            )
        }
    }

    private static func fetchEnabledKeyboardInputSources() -> [KeyboardInputSourceInfo] {
        let filterDict: [String: Any] = [
            kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String,
            kTISPropertyInputSourceIsSelectCapable as String: true,
            kTISPropertyInputSourceIsEnabled as String: true
        ]
        let filter = filterDict as CFDictionary

        guard let rawList = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] else {
            return []
        }

        var result: [KeyboardInputSourceInfo] = []
        var seen = Set<String>()
        for source in rawList {
            guard let sourceID = tisStringProperty(source, key: kTISPropertyInputSourceID),
                  seen.insert(sourceID).inserted else {
                continue
            }
            let name = tisStringProperty(source, key: kTISPropertyLocalizedName) ?? sourceID
            let short = makeShortLabel(sourceID: sourceID, localizedName: name)
            result.append(KeyboardInputSourceInfo(id: sourceID, localizedName: name, shortLabel: short))
        }
        return result
    }

    private static func currentKeyboardInputSource() -> KeyboardInputSourceInfo? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let sourceID = tisStringProperty(source, key: kTISPropertyInputSourceID) else {
            return nil
        }
        let name = tisStringProperty(source, key: kTISPropertyLocalizedName) ?? sourceID
        return KeyboardInputSourceInfo(
            id: sourceID,
            localizedName: name,
            shortLabel: makeShortLabel(sourceID: sourceID, localizedName: name)
        )
    }

    @discardableResult
    private static func selectKeyboardInputSource(id targetID: String) -> Bool {
        let filterDict: [String: Any] = [
            kTISPropertyInputSourceID as String: targetID
        ]
        guard let list = TISCreateInputSourceList(filterDict as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource],
              let source = list.first else {
            return false
        }
        return TISSelectInputSource(source) == noErr
    }

    private static func tisStringProperty(_ source: TISInputSource, key: CFString) -> String? {
        guard let ptr = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(ptr).takeUnretainedValue() as String
    }

    private static func makeShortLabel(sourceID: String, localizedName: String) -> String {
        let lower = (sourceID + " " + localizedName).lowercased()
        if lower.contains("korean") || lower.contains("hangul") || lower.contains("2set") || lower.contains("3set") {
            return "한"
        }
        if lower.contains("japanese") || lower.contains("hiragana") || lower.contains("kotoeri") {
            return "あ"
        }
        if lower.contains("katakana") {
            return "ア"
        }
        if lower.contains("pinyin") || lower.contains("chinese") || lower.contains("zhuyin") || lower.contains("wubi") {
            return "中"
        }
        if lower.contains("abc") || lower.contains("u.s.") || lower.contains("keylayout.us") || lower.contains("english") {
            return "EN"
        }
        let letters = localizedName.filter { $0.isLetter }
        if letters.count >= 2 {
            return String(letters.prefix(2)).uppercased()
        }
        return String(localizedName.prefix(3)).uppercased()
    }

    public func makeSettingsView(_ context: ModuleSettingsContext) -> AnyView {
        AnyView(InputControlSettingsView(module: self, context: context))
    }
}

private struct InputControlSettingsView: View {
    let module: InputControlModule
    let context: ModuleContext

    private var config: InputControlConfig {
        context.configStore.decodeModuleConfig(
            InputControlConfig.self,
            moduleID: RigModuleID.input,
            default: .defaultValue
        )
    }

    private func updateConfig(_ mutate: (inout InputControlConfig) -> Void) {
        var copy = config
        mutate(&copy)
        context.configStore.encodeModuleConfig(copy, moduleID: RigModuleID.input)
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<InputControlConfig, Value>) -> Binding<Value> {
        Binding(
            get: { config[keyPath: keyPath] },
            set: { value in updateConfig { $0[keyPath: keyPath] = value } }
        )
    }

    private var sideButtons: Binding<SideButtonNavStyle?> {
        Binding(
            get: { config.sideButtonNavigation ? config.sideButtonStyle : nil },
            set: { style in
                updateConfig {
                    $0.sideButtonNavigation = style != nil
                    if let style { $0.sideButtonStyle = style }
                }
            }
        )
    }

    private func ruleBinding(for bundleID: String) -> Binding<String> {
        Binding(
            get: { config.appInputSourceRules[bundleID] ?? module.availableInputSources.first?.id ?? "" },
            set: { sourceID in updateConfig { $0.appInputSourceRules[bundleID] = sourceID } }
        )
    }

    var body: some View {
        Section {
            SettingsToggle("Reverse scroll direction", isOn: binding(\.reverseMouseScroll))
            SettingsToggle("Smooth scrolling", isOn: binding(\.smoothScroll))
            Picker("Middle button", selection: binding(\.middleButtonMode)) {
                ForEach(MiddleButtonMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            Picker("Side buttons", selection: sideButtons) {
                Text("Off").tag(SideButtonNavStyle?.none)
                ForEach(SideButtonNavStyle.allCases) { style in
                    Text(style.title).tag(SideButtonNavStyle?.some(style))
                }
            }
        } header: {
            Text("Mouse")
        } footer: {
            Text("Applies to mice only. Trackpad scrolling is unchanged.")
        }

        Section("Keyboard") {
            SettingsToggle("Caps Lock as Hyper key", isOn: binding(\.hyperkeyEnabled))
            SettingsSubToggle("Press Caps Lock alone for Escape", isOn: binding(\.hyperkeyTapEscape))
                .disabled(!config.hyperkeyEnabled)
        }

        if module.availableInputSources.count >= 2 {
            Section("Input source") {
                Picker("Switch automatically", selection: binding(\.inputSourceMode)) {
                    ForEach(InputSourceMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                if config.inputSourceMode == .rules {
                    ForEach(config.appInputSourceRules.keys.sorted(), id: \.self) { bundleID in
                        HStack {
                            AppLabel(AppReference(bundleID: bundleID))
                            Spacer()
                            Picker("Input source", selection: ruleBinding(for: bundleID)) {
                                ForEach(module.availableInputSources) { source in
                                    Text(source.localizedName).tag(source.id)
                                }
                            }
                            .labelsHidden()
                            .fixedSize()
                            RemoveButton {
                                updateConfig { $0.appInputSourceRules.removeValue(forKey: bundleID) }
                            }
                        }
                    }
                    Button("Add App…") {
                        guard let app = AppReference.choose(),
                              config.appInputSourceRules[app.bundleID] == nil,
                              let firstSource = module.availableInputSources.first else { return }
                        updateConfig { $0.appInputSourceRules[app.bundleID] = firstSource.id }
                    }
                }
                SettingsToggle("Show indicator when switching", isOn: binding(\.showInputSourceHUD))
            }
        }

        Section {
            DisclosureGroup("Advanced") {
                SettingsToggle("Linear pointer acceleration", isOn: binding(\.linearPointer))
                LabeledContent("Mouse scroll speed") {
                    HStack {
                        Slider(
                            value: Binding(
                                get: { config.scrollMultiplier },
                                set: { value in updateConfig { $0.scrollMultiplier = (value * 4).rounded() / 4 } }
                            ),
                            in: 0.5...3.0,
                            step: 0.25
                        )
                        .frame(width: 120)
                        Text(String(format: "%.2gx", config.scrollMultiplier))
                            .monospacedDigit()
                            .frame(width: 38, alignment: .trailing)
                    }
                }
            }
        }
        .onAppear {
            module.refreshAvailableInputSources()
        }
    }
}
