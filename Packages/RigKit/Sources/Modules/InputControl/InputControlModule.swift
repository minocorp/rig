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
        case .brackets: return "⌘[ / ⌘] (Standard macOS)"
        case .arrows: return "⌘← / ⌘→ (Browser / IDE)"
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
        case .spacesGesture: return "Mission Control & Spaces Drag"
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
    var inputSourceAutoSwitch: Bool
    var rememberPerAppInputSource: Bool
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
        inputSourceAutoSwitch: true,
        rememberPerAppInputSource: true,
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
        inputSourceAutoSwitch: Bool = true,
        rememberPerAppInputSource: Bool = true,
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
        self.inputSourceAutoSwitch = inputSourceAutoSwitch
        self.rememberPerAppInputSource = rememberPerAppInputSource
        self.showInputSourceHUD = showInputSourceHUD
        self.appInputSourceRules = appInputSourceRules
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
        self.inputSourceAutoSwitch = try c.decodeIfPresent(Bool.self, forKey: .inputSourceAutoSwitch) ?? true
        self.rememberPerAppInputSource = try c.decodeIfPresent(Bool.self, forKey: .rememberPerAppInputSource) ?? true
        self.showInputSourceHUD = try c.decodeIfPresent(Bool.self, forKey: .showInputSourceHUD) ?? true
        self.appInputSourceRules = try c.decodeIfPresent([String: String].self, forKey: .appInputSourceRules) ?? [:]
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

/// Exponential-decay 120Hz smooth scroll animator posting fractional pixel scroll steps with zero idle CPU.
private final class SmoothScrollAnimator: @unchecked Sendable {
    static let syntheticTag: Int64 = 0x52494753 // 'RIGS'

    private struct State {
        var remainingX: Double = 0
        var remainingY: Double = 0
        var fracX: Double = 0
        var fracY: Double = 0
        var activeFlags: CGEventFlags = []
        var running: Bool = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let queue = DispatchQueue(label: "ai.minocorp.rig.input.smooth-scroll", qos: .userInteractive)
    private var timer: DispatchSourceTimer?

    func impulse(dx: Double, dy: Double, flags: CGEventFlags) {
        let needsStart: Bool = lock.withLock { state in
            // Reversing scroll direction immediately cancels opposite residual momentum.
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
    public let id = RigModuleID.input
    public let name = "Input"
    public let summary = "Mouse scroll tuning, smooth scrolling, linear pointer, Hyperkey, and per-app input sources"
    public let category: ModuleCategory = .inputAndTweaks
    public let symbolName = "computermouse"
    public let keywords = ["mouse", "scroll", "smooth", "acceleration", "linear", "side buttons", "hyperkey", "caps lock", "keyboard", "input source", "korean", "language"]
    public let requiredPermissions: Set<SystemPermission> = [.accessibility]

    private static let savedScalingDefaultsKey = "rig.input.savedOriginalMouseScaling"
    private static let hyperkeyHIDActiveKey = "rig.input.hyperkeyHIDActive"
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

    public init() {
        self.availableInputSources = Self.fetchEnabledKeyboardInputSources()
    }

    public func start(context: ModuleContext) async throws {
        moduleContext = context
        refreshAvailableInputSources()
        lastReportedInputSourceID = Self.currentKeyboardInputSource()?.id
        applyConfiguration(from: context)
        installEventTapHandlers(context: context)
        installInputSourceObservers()
    }

    public func stop() async {
        moduleContext?.eventTap.setPointerHandler(id: "\(id).pointer", handler: nil)
        moduleContext?.eventTap.setKeyHandler(id: "\(id).hyperkey", handler: nil)
        smoothAnimator.stop()
        removeInputSourceObservers()
        restoreLinearPointerIfNeeded()
        setHyperkeyHIDMapping(enabled: false)
    }

    public func reloadConfig(context: ModuleContext) async {
        applyConfiguration(from: context)
    }

    public func refreshAvailableInputSources() {
        availableInputSources = Self.fetchEnabledKeyboardInputSources()
    }

    // MARK: - Configuration Application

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

        applyLinearPointer(enabled: cfg.linearPointer)
        setHyperkeyHIDMapping(enabled: cfg.hyperkeyEnabled)
    }

    private func applyLinearPointer(enabled: Bool) {
        let defaults = UserDefaults.standard
        if enabled {
            if defaults.object(forKey: Self.savedScalingDefaultsKey) == nil {
                var current = 0.0
                if RigGetMouseScaling(&current), current >= 0 {
                    defaults.set(current, forKey: Self.savedScalingDefaultsKey)
                }
            }
            _ = RigSetPointerLinear(true)
        } else {
            restoreLinearPointerIfNeeded()
        }
    }

    private func restoreLinearPointerIfNeeded() {
        let defaults = UserDefaults.standard
        _ = RigSetPointerLinear(false)
        if defaults.object(forKey: Self.savedScalingDefaultsKey) != nil {
            let original = defaults.double(forKey: Self.savedScalingDefaultsKey)
            if original >= 0 {
                _ = RigSetMouseScaling(original)
            }
            defaults.removeObject(forKey: Self.savedScalingDefaultsKey)
        }
    }

    private func setHyperkeyHIDMapping(enabled: Bool) {
        let defaults = UserDefaults.standard
        let currentlyMapped = defaults.bool(forKey: Self.hyperkeyHIDActiveKey)
        if enabled == currentlyMapped {
            return
        }
        defaults.set(enabled, forKey: Self.hyperkeyHIDActiveKey)

        // Remap Caps Lock (0x700000039) -> F18 (0x70000006D) at HID level so press/release is crisp with zero Caps Lock latch.
        let payload = enabled
            ? #"{"UserKeyMapping":[{"HIDKeyboardModifierMappingSrc":30064771129,"HIDKeyboardModifierMappingDst":30064771181}]}"#
            : #"{"UserKeyMapping":[]}"#

        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
            process.arguments = ["property", "--set", payload]
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            try? process.run()
            process.waitUntilExit()
        }
    }

    // MARK: - Event Tap Installation & Handlers (Zero AppKit Off Main Thread)

    private func installEventTapHandlers(context: ModuleContext) {
        context.eventTap.setPointerHandler(id: "\(id).pointer", priority: 50) { [weak self] type, event in
            guard let self else { return .passThrough }
            return self.handlePointerEvent(type: type, event: event)
        }

        context.eventTap.setKeyHandler(id: "\(id).hyperkey", priority: 30) { [weak self] type, keyCode, flags, event in
            guard let self else { return .passThrough }
            return self.handleHyperkeyEvent(type: type, keyCode: keyCode, flags: flags, event: event)
        }
    }

    private nonisolated func handlePointerEvent(type: CGEventType, event: CGEvent) -> EventTapDecision {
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

    private nonisolated func handleScrollWheel(_ event: CGEvent) -> EventTapDecision {
        // Only touch discrete mouse wheel events; leave trackpad continuous gestures untouched.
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

        // Vertical axis (axis 1): fixed-point, point, and integer deltas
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

        // Horizontal axis (axis 2): fixed-point, point, and integer deltas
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

    private nonisolated func handleOtherMouse(type: CGEventType, event: CGEvent) -> EventTapDecision {
        let button = event.getIntegerValueField(.mouseEventButtonNumber)

        // Side buttons: 3 = Back, 4 = Forward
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

        // Middle button: 2 = Optional Mission Control / Spaces gesture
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
    ) -> EventTapDecision {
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

    // MARK: - Multilingual Input Source Auto-Switch & HUD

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
        guard availableInputSources.count >= 2, config.inputSourceAutoSwitch else { return }

        let targetID: String?
        if let explicit = config.appInputSourceRules[bundleID] {
            targetID = explicit
        } else if config.rememberPerAppInputSource, let remembered = rememberedSourceByBundleID[bundleID] {
            targetID = remembered
        } else {
            targetID = nil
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

    // MARK: - Settings View

    public func makeSettingsView(context: ModuleContext) -> AnyView {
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

    private var runningApps: [(bundleID: String, name: String)] {
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular,
                  let bid = app.bundleIdentifier,
                  bid != Bundle.main.bundleIdentifier,
                  seen.insert(bid).inserted else {
                return nil
            }
            return (bid, app.localizedName ?? bid)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupedSection("Mouse & Scroll") {
                SettingsRow(
                    "Reverse mouse wheel scroll only",
                    subtitle: "Flips vertical and horizontal discrete wheel axes while keeping trackpad natural scroll."
                ) {
                    Toggle("", isOn: Binding(
                        get: { config.reverseMouseScroll },
                        set: { v in updateConfig { $0.reverseMouseScroll = v } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                InsetDivider()
                SettingsRow(
                    "Smooth wheel scrolling",
                    subtitle: "Interpolates stepped mouse wheel clicks with exponential-decay pixel frames."
                ) {
                    Toggle("", isOn: Binding(
                        get: { config.smoothScroll },
                        set: { v in updateConfig { $0.smoothScroll = v } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                InsetDivider()
                SettingsRow("Mouse scroll speed") {
                    HStack(spacing: 10) {
                        Slider(
                            value: Binding(
                                get: { config.scrollMultiplier },
                                set: { v in updateConfig { $0.scrollMultiplier = (v * 4).rounded() / 4 } }
                            ),
                            in: 0.5...3.0,
                            step: 0.25
                        )
                        .frame(width: 120)
                        Text(String(format: "%.2gx", config.scrollMultiplier))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 38, alignment: .trailing)
                    }
                }
                InsetDivider()
                SettingsRow(
                    "Disable mouse pointer acceleration",
                    subtitle: "Applies linear pointer tracking and safely restores your original curve on exit."
                ) {
                    Toggle("", isOn: Binding(
                        get: { config.linearPointer },
                        set: { v in updateConfig { $0.linearPointer = v } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                InsetDivider()
                SettingsRow("Side buttons (Back / Forward)") {
                    Toggle("", isOn: Binding(
                        get: { config.sideButtonNavigation },
                        set: { v in updateConfig { $0.sideButtonNavigation = v } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                if config.sideButtonNavigation {
                    InsetDivider()
                    SettingsRow("Side button shortcut") {
                        Picker("", selection: Binding(
                            get: { config.sideButtonStyle },
                            set: { v in updateConfig { $0.sideButtonStyle = v } }
                        )) {
                            ForEach(SideButtonNavStyle.allCases) { style in
                                Text(style.title).tag(style)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 190)
                    }
                }
                InsetDivider()
                SettingsRow(
                    "Middle button gesture",
                    subtitle: "Click for Mission Control, or drag left/right/up/down for Spaces and Exposé."
                ) {
                    Picker("", selection: Binding(
                        get: { config.middleButtonMode },
                        set: { v in updateConfig { $0.middleButtonMode = v } }
                    )) {
                        ForEach(MiddleButtonMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 210)
                }
            }

            GroupedSection("Keyboard — Hyperkey") {
                SettingsRow(
                    "Caps Lock as Hyperkey (⌃⌥⇧⌘)",
                    subtitle: "Hold Caps Lock with any key to trigger ⌃⌥⇧⌘ shortcuts without toggling Caps Lock."
                ) {
                    Toggle("", isOn: Binding(
                        get: { config.hyperkeyEnabled },
                        set: { v in updateConfig { $0.hyperkeyEnabled = v } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                if config.hyperkeyEnabled {
                    InsetDivider()
                    SettingsRow(
                        "Quick-tap Caps Lock for Escape",
                        subtitle: "Tapping and releasing Caps Lock alone sends Escape."
                    ) {
                        Toggle("", isOn: Binding(
                            get: { config.hyperkeyTapEscape },
                            set: { v in updateConfig { $0.hyperkeyTapEscape = v } }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                }
            }

            // CRITICAL: Hide the entire Input Source section when fewer than 2 keyboard input sources are enabled.
            if module.availableInputSources.count >= 2 {
                GroupedSection("Input Source Auto-Switch") {
                    SettingsRow(
                        "Automatically switch input source per app",
                        subtitle: "Applies per-app rules or remembers your last keyboard layout for each app."
                    ) {
                        Toggle("", isOn: Binding(
                            get: { config.inputSourceAutoSwitch },
                            set: { v in updateConfig { $0.inputSourceAutoSwitch = v } }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                    InsetDivider()
                    SettingsRow("Remember last input source per app") {
                        Toggle("", isOn: Binding(
                            get: { config.rememberPerAppInputSource },
                            set: { v in updateConfig { $0.rememberPerAppInputSource = v } }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                    InsetDivider()
                    SettingsRow(
                        "Show HUD pill on input source change",
                        subtitle: "Briefly displays the active language indicator when switching layouts."
                    ) {
                        Toggle("", isOn: Binding(
                            get: { config.showInputSourceHUD },
                            set: { v in updateConfig { $0.showInputSourceHUD = v } }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                    InsetDivider()
                    SettingsRow("Per-app input source rules") {
                        Menu("Add App Rule") {
                            ForEach(runningApps.filter { config.appInputSourceRules[$0.bundleID] == nil }, id: \.bundleID) { app in
                                Button(app.name) {
                                    if let firstSource = module.availableInputSources.first {
                                        updateConfig { $0.appInputSourceRules[app.bundleID] = firstSource.id }
                                    }
                                }
                            }
                        }
                        .frame(width: 130)
                    }

                    ForEach(config.appInputSourceRules.keys.sorted(), id: \.self) { bundleID in
                        InsetDivider()
                        SettingsRow(bundleID) {
                            HStack(spacing: 8) {
                                Picker("", selection: Binding(
                                    get: { config.appInputSourceRules[bundleID] ?? module.availableInputSources.first?.id ?? "" },
                                    set: { sourceID in updateConfig { $0.appInputSourceRules[bundleID] = sourceID } }
                                )) {
                                    ForEach(module.availableInputSources) { source in
                                        Text("\(source.shortLabel) — \(source.localizedName)").tag(source.id)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 180)

                                Button(role: .destructive) {
                                    updateConfig { $0.appInputSourceRules.removeValue(forKey: bundleID) }
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
        }
        .onAppear {
            module.refreshAvailableInputSources()
        }
    }
}
