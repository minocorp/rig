import Foundation
import CoreGraphics
import PlatformCBridge

public enum EventTapDecision: Sendable {
    case passThrough
    case swallow
}

/// Unified, thread-safe CGEventTap engine with two isolated CFRunLoop lanes:
/// 1. Pointer/Scroll lane (`.userInteractive`, lock-free snapshot dispatch)
/// 2. Keyboard/Media lane (deterministic priority ordering, pure CoreGraphics TLV media parsing)
public final class EventTapEngine: @unchecked Sendable {
    public typealias PointerHandler = @Sendable (CGEventType, CGEvent) -> EventTapDecision
    public typealias KeyHandler = @Sendable (CGEventType, UInt32, CGEventFlags, CGEvent) -> EventTapDecision
    public typealias MediaKeyHandler = @Sendable (Int32, Bool, Bool) -> EventTapDecision

    private struct Prioritized<Handler> {
        let id: String
        let priority: Int
        let handler: Handler
    }

    public var onTapFailure: (@Sendable (String) -> Void)?

    private final class Lane: @unchecked Sendable {
        let label: String
        let eventMask: CGEventMask
        let callback: (CGEventType, CGEvent) -> CGEvent?
        let onFailure: (String) -> Void

        private let lock = NSLock()
        private var generation: UInt64 = 0
        private var runLoop: CFRunLoop?
        private var tap: CFMachPort?
        private var source: CFRunLoopSource?
        private var isActive = false
        private var timeoutStreak = 0

        init(
            label: String,
            eventMask: CGEventMask,
            callback: @escaping (CGEventType, CGEvent) -> CGEvent?,
            onFailure: @escaping (String) -> Void
        ) {
            self.label = label
            self.eventMask = eventMask
            self.callback = callback
            self.onFailure = onFailure
        }

        func startIfNeeded() {
            lock.lock()
            if isActive {
                lock.unlock()
                return
            }
            isActive = true
            generation &+= 1
            let myGen = generation
            timeoutStreak = 0
            lock.unlock()

            let thread = Thread { [weak self] in
                self?.runWorker(expectedGeneration: myGen)
            }
            thread.name = "ai.minocorp.rig.tap.\(label)"
            thread.qualityOfService = .userInteractive
            thread.start()
        }

        func stop() {
            lock.lock()
            isActive = false
            generation &+= 1
            let rl = runLoop
            let machPort = tap
            let src = source
            runLoop = nil
            tap = nil
            source = nil
            lock.unlock()

            if let machPort {
                CGEvent.tapEnable(tap: machPort, enable: false)
                CFMachPortInvalidate(machPort)
            }
            if let rl {
                if let src {
                    CFRunLoopRemoveSource(rl, src, .commonModes)
                }
                CFRunLoopStop(rl)
            }
        }

        private func runWorker(expectedGeneration: UInt64) {
            let userInfo = Unmanaged.passUnretained(self).toOpaque()
            guard let createdTap = CGEvent.tapCreate(
                tap: .cghidEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: eventMask,
                callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                    guard let refcon else { return Unmanaged.passUnretained(event) }
                    let lane = Unmanaged<Lane>.fromOpaque(refcon).takeUnretainedValue()
                    return lane.handle(type: type, event: event)
                },
                userInfo: userInfo
            ) else {
                lock.lock()
                if generation == expectedGeneration {
                    isActive = false
                }
                lock.unlock()
                onFailure("Event tap '\(label)' could not be created (check Accessibility / Input Monitoring).")
                return
            }

            let createdSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, createdTap, 0)
            let currentRL = CFRunLoopGetCurrent()

            lock.lock()
            guard isActive, generation == expectedGeneration else {
                lock.unlock()
                CGEvent.tapEnable(tap: createdTap, enable: false)
                CFMachPortInvalidate(createdTap)
                return
            }
            tap = createdTap
            source = createdSource
            runLoop = currentRL
            lock.unlock()

            CFRunLoopAddSource(currentRL, createdSource, .commonModes)
            CGEvent.tapEnable(tap: createdTap, enable: true)
            CFRunLoopRun()

            // Cleanup after run loop stops
            CFRunLoopRemoveSource(currentRL, createdSource, .commonModes)
            CGEvent.tapEnable(tap: createdTap, enable: false)
            CFMachPortInvalidate(createdTap)
        }

        private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                lock.lock()
                timeoutStreak += 1
                let streak = timeoutStreak
                let activeTap = tap
                lock.unlock()

                if streak >= 5 {
                    stop()
                    onFailure("Event tap '\(label)' disabled repeatedly by macOS timeout.")
                } else if let activeTap {
                    CGEvent.tapEnable(tap: activeTap, enable: true)
                }
                return Unmanaged.passUnretained(event)
            }

            if timeoutStreak != 0 {
                lock.lock()
                timeoutStreak = 0
                lock.unlock()
            }

            if let outEvent = callback(type, event) {
                return Unmanaged.passUnretained(outEvent)
            }
            return nil
        }
    }

    private let handlersLock = NSLock()
    private var pointerHandlers: [Prioritized<PointerHandler>] = []
    private var keyHandlers: [Prioritized<KeyHandler>] = []
    private var mediaHandlers: [Prioritized<MediaKeyHandler>] = []
    private var isSuspended: Bool = false

    private var pointerLane: Lane!
    private var keyboardLane: Lane!

    public init() {
        let pointerMask: CGEventMask =
            (1 << CGEventType.scrollWheel.rawValue)
            | (1 << CGEventType.otherMouseDown.rawValue)
            | (1 << CGEventType.otherMouseUp.rawValue)
            | (1 << CGEventType.otherMouseDragged.rawValue)

        let keyboardMask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
            | (1 << 14) // NX_SYSDEFINED

        self.pointerLane = Lane(
            label: "pointer",
            eventMask: pointerMask,
            callback: { [weak self] type, event in
                self?.dispatchPointer(type: type, event: event) ?? event
            },
            onFailure: { [weak self] msg in
                self?.onTapFailure?(msg)
            }
        )

        self.keyboardLane = Lane(
            label: "keyboard",
            eventMask: keyboardMask,
            callback: { [weak self] type, event in
                self?.dispatchKeyboard(type: type, event: event) ?? event
            },
            onFailure: { [weak self] msg in
                self?.onTapFailure?(msg)
            }
        )
    }

    public func setSuspended(_ suspended: Bool) {
        handlersLock.lock()
        isSuspended = suspended
        handlersLock.unlock()
    }

    public func setPointerHandler(id: String, priority: Int = 100, handler: PointerHandler?) {
        handlersLock.lock()
        pointerHandlers.removeAll { $0.id == id }
        if let handler {
            pointerHandlers.append(Prioritized(id: id, priority: priority, handler: handler))
            pointerHandlers.sort { $0.priority < $1.priority }
        }
        let hasAny = !pointerHandlers.isEmpty
        handlersLock.unlock()

        if hasAny {
            pointerLane.startIfNeeded()
        } else {
            pointerLane.stop()
        }
    }

    public func setKeyHandler(id: String, priority: Int = 100, handler: KeyHandler?) {
        handlersLock.lock()
        keyHandlers.removeAll { $0.id == id }
        if let handler {
            keyHandlers.append(Prioritized(id: id, priority: priority, handler: handler))
            keyHandlers.sort { $0.priority < $1.priority }
        }
        let hasAny = !keyHandlers.isEmpty || !mediaHandlers.isEmpty
        handlersLock.unlock()

        if hasAny {
            keyboardLane.startIfNeeded()
        } else {
            keyboardLane.stop()
        }
    }

    public func setMediaKeyHandler(id: String, priority: Int = 100, handler: MediaKeyHandler?) {
        handlersLock.lock()
        mediaHandlers.removeAll { $0.id == id }
        if let handler {
            mediaHandlers.append(Prioritized(id: id, priority: priority, handler: handler))
            mediaHandlers.sort { $0.priority < $1.priority }
        }
        let hasAny = !keyHandlers.isEmpty || !mediaHandlers.isEmpty
        handlersLock.unlock()

        if hasAny {
            keyboardLane.startIfNeeded()
        } else {
            keyboardLane.stop()
        }
    }

    public func removeHandlers(prefix: String) {
        handlersLock.lock()
        pointerHandlers.removeAll { $0.id.hasPrefix(prefix) }
        keyHandlers.removeAll { $0.id.hasPrefix(prefix) }
        mediaHandlers.removeAll { $0.id.hasPrefix(prefix) }
        let hasPointer = !pointerHandlers.isEmpty
        let hasKey = !keyHandlers.isEmpty || !mediaHandlers.isEmpty
        handlersLock.unlock()

        if !hasPointer { pointerLane.stop() }
        if !hasKey { keyboardLane.stop() }
    }

    public func stopAll() {
        handlersLock.lock()
        pointerHandlers.removeAll()
        keyHandlers.removeAll()
        mediaHandlers.removeAll()
        handlersLock.unlock()
        pointerLane.stop()
        keyboardLane.stop()
    }

    private func dispatchPointer(type: CGEventType, event: CGEvent) -> CGEvent? {
        handlersLock.lock()
        if isSuspended {
            handlersLock.unlock()
            return event
        }
        let snapshot = pointerHandlers
        handlersLock.unlock()

        for entry in snapshot {
            if entry.handler(type, event) == .swallow {
                return nil
            }
        }
        return event
    }

    private func dispatchKeyboard(type: CGEventType, event: CGEvent) -> CGEvent? {
        handlersLock.lock()
        if isSuspended {
            handlersLock.unlock()
            return event
        }
        let keys = keyHandlers
        let media = mediaHandlers
        handlersLock.unlock()

        if type.rawValue == 14 {
            guard !media.isEmpty else { return event }
            var info = RigMediaKeyInfo(keyCode: 0, isKeyDown: false, isRepeat: false)
            guard RigParseMediaKeyEvent(event, &info) else { return event }
            for entry in media {
                if entry.handler(info.keyCode, info.isKeyDown, info.isRepeat) == .swallow {
                    return nil
                }
            }
            return event
        }

        guard !keys.isEmpty else { return event }
        let keyCode = UInt32(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        for entry in keys {
            if entry.handler(type, keyCode, flags, event) == .swallow {
                return nil
            }
        }
        return event
    }
}
