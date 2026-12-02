import Foundation
import ApplicationServices
import CoreGraphics
import os

public struct InputTapConfiguration: Sendable, Equatable {
    public var enabled: Bool
    public var reverseMouseScroll: Bool
    public var scrollMultiplier: Double
    public var sideButtonNavigation: Bool

    public init(
        enabled: Bool = false,
        reverseMouseScroll: Bool = true,
        scrollMultiplier: Double = 1.0,
        sideButtonNavigation: Bool = true
    ) {
        self.enabled = enabled
        self.reverseMouseScroll = reverseMouseScroll
        self.scrollMultiplier = scrollMultiplier
        self.sideButtonNavigation = sideButtonNavigation
    }
}

/// Tier-A high-frequency input tap running exclusively on a dedicated
/// user-interactive thread with its own CFRunLoop. Zero AppKit or AX calls.
public final class DedicatedInputTap: @unchecked Sendable {
    private static let syntheticEventTag: Int64 = 0x52494749 // 'RIGI'

    private let configLock = OSAllocatedUnfairLock(initialState: InputTapConfiguration())
    private let lifecycleLock = NSLock()
    private var workerThread: Thread?
    private var runLoop: CFRunLoop?
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var timeoutStreak: Int = 0

    public init() {}

    public func update(configuration: InputTapConfiguration) {
        configLock.withLock { $0 = configuration }
        if configuration.enabled {
            startIfNeeded()
        } else {
            stop()
        }
    }

    public func stop() {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        teardownLocked()
    }

    private func startIfNeeded() {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        guard workerThread == nil else { return }

        let thread = Thread { [weak self] in
            self?.runWorkerLoop()
        }
        thread.name = "ai.minocorp.rig.input-tap"
        thread.qualityOfService = .userInteractive
        workerThread = thread
        thread.start()
    }

    private func teardownLocked() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let rl = runLoop, let source = runLoopSource {
            CFRunLoopRemoveSource(rl, source, .commonModes)
            CFRunLoopStop(rl)
        }
        eventTap = nil
        runLoopSource = nil
        runLoop = nil
        workerThread = nil
    }

    private func runWorkerLoop() {
        let mask: CGEventMask =
            (1 << CGEventType.scrollWheel.rawValue)
            | (1 << CGEventType.otherMouseDown.rawValue)

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let owner = Unmanaged<DedicatedInputTap>.fromOpaque(userInfo).takeUnretainedValue()
                return owner.handle(type: type, event: event)
            },
            userInfo: userInfo
        ) else {
            lifecycleLock.lock()
            workerThread = nil
            lifecycleLock.unlock()
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        let currentRL = CFRunLoopGetCurrent()

        lifecycleLock.lock()
        self.eventTap = tap
        self.runLoopSource = source
        self.runLoop = currentRL
        self.timeoutStreak = 0
        lifecycleLock.unlock()

        if let source, let currentRL {
            CFRunLoopAddSource(currentRL, source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            CFRunLoopRun()
        }
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap, timeoutStreak < 5, AXIsProcessTrusted() {
                timeoutStreak += 1
                CGEvent.tapEnable(tap: tap, enable: true)
            } else {
                stop()
            }
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventTag {
            return Unmanaged.passUnretained(event)
        }

        let cfg = configLock.withLock { $0 }
        guard cfg.enabled else {
            return Unmanaged.passUnretained(event)
        }

        timeoutStreak = 0

        if type == .scrollWheel {
            // Only modify discrete mouse wheel events; leave trackpad continuous gestures untouched.
            let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous)
            if isContinuous == 0 {
                let sign: Double = cfg.reverseMouseScroll ? -1.0 : 1.0
                let factor = sign * max(0.25, min(5.0, cfg.scrollMultiplier))

                let deltaY = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
                let deltaX = event.getIntegerValueField(.scrollWheelEventDeltaAxis2)
                if deltaY != 0 {
                    let nextY = Int64((Double(deltaY) * factor).rounded())
                    event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: nextY == 0 ? (deltaY > 0 ? Int64(sign) : -Int64(sign)) : nextY)
                }
                if deltaX != 0 && cfg.reverseMouseScroll {
                    event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: -deltaX)
                }

                let fixedY = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
                if fixedY != 0 {
                    event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: fixedY * factor)
                }
                let pointY = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
                if pointY != 0 {
                    event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: pointY * factor)
                }
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .otherMouseDown && cfg.sideButtonNavigation {
            let buttonNumber = event.getIntegerValueField(.mouseEventButtonNumber)
            if buttonNumber == 3 || buttonNumber == 4 {
                // Button 3 -> Cmd+[ (Back), Button 4 -> Cmd+] (Forward)
                let keyCode: CGKeyCode = buttonNumber == 3 ? 33 : 30
                postShortcut(keyCode: keyCode, flags: .maskCommand)
                return nil
            }
        }

        return Unmanaged.passUnretained(event)
    }

    private func postShortcut(keyCode: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        if let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true) {
            down.flags = flags
            down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            down.post(tap: .cgSessionEventTap)
        }
        if let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) {
            up.flags = flags
            up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            up.post(tap: .cgSessionEventTap)
        }
    }
}
