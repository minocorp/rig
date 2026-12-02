import Foundation
import ApplicationServices
import CoreGraphics
import PlatformCBridge
import os

public enum ScopedEventDecision: Sendable {
    case passThrough
    case swallow
}

/// Tier-B dedicated non-main CFRunLoop tap for keyboard state machines
/// (Window Switcher, Keyboard Clean Lock) and media keys (Display Control).
/// Never subscribes to high-frequency mouseMoved or scrollWheel events.
public final class ScopedEventTap: @unchecked Sendable {
    public typealias KeyHandler = @Sendable (_ type: CGEventType, _ keyCode: UInt32, _ flags: CGEventFlags) -> ScopedEventDecision
    public typealias MediaKeyHandler = @Sendable (_ info: RigMediaKeyInfo) -> ScopedEventDecision

    private struct Handlers {
        var keyHandlers: [String: KeyHandler] = [:]
        var mediaHandlers: [String: MediaKeyHandler] = [:]
    }

    private let handlersLock = OSAllocatedUnfairLock(initialState: Handlers())
    private let lifecycleLock = NSLock()
    private var workerThread: Thread?
    private var runLoop: CFRunLoop?
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var timeoutStreak: Int = 0

    public init() {}

    public func setKeyHandler(id: String, handler: KeyHandler?) {
        let needsRunning = handlersLock.withLock { state -> Bool in
            state.keyHandlers[id] = handler
            return !state.keyHandlers.isEmpty || !state.mediaHandlers.isEmpty
        }
        updateLifecycle(shouldRun: needsRunning)
    }

    public func setMediaKeyHandler(id: String, handler: MediaKeyHandler?) {
        let needsRunning = handlersLock.withLock { state -> Bool in
            state.mediaHandlers[id] = handler
            return !state.keyHandlers.isEmpty || !state.mediaHandlers.isEmpty
        }
        updateLifecycle(shouldRun: needsRunning)
    }

    public func stopAll() {
        handlersLock.withLock { state in
            state.keyHandlers.removeAll()
            state.mediaHandlers.removeAll()
        }
        stop()
    }

    public func stop() {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        teardownLocked()
    }

    private func updateLifecycle(shouldRun: Bool) {
        if shouldRun {
            startIfNeeded()
        } else {
            stop()
        }
    }

    private func startIfNeeded() {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        guard workerThread == nil else { return }

        let thread = Thread { [weak self] in
            self?.runWorkerLoop()
        }
        thread.name = "ai.minocorp.rig.scoped-tap"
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
        // Subscribe only to keyDown, keyUp, flagsChanged, and NX_SYSDEFINED (14).
        let sysDefinedMask: CGEventMask = 1 << 14
        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
            | sysDefinedMask

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let owner = Unmanaged<ScopedEventTap>.fromOpaque(userInfo).takeUnretainedValue()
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

        timeoutStreak = 0

        let snapshot = handlersLock.withLock { $0 }

        if type.rawValue == 14 {
            if !snapshot.mediaHandlers.isEmpty {
                var info = RigMediaKeyInfo(keyCode: 0, isKeyDown: false, isRepeat: false)
                if RigParseMediaKeyEvent(event, &info) {
                    for (_, handler) in snapshot.mediaHandlers {
                        if handler(info) == .swallow {
                            return nil
                        }
                    }
                }
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown || type == .keyUp || type == .flagsChanged {
            let keyCode = UInt32(event.getIntegerValueField(.keyboardEventKeycode))
            let flags = event.flags
            for (_, handler) in snapshot.keyHandlers {
                if handler(type, keyCode, flags) == .swallow {
                    return nil
                }
            }
        }

        return Unmanaged.passUnretained(event)
    }
}
