import CoreGraphics
import Foundation

/// A created event tap. `InputRouter` talks to taps only through this, so tests can
/// replace real taps with fakes.
public protocol EventTap: AnyObject, Sendable {
    func enable()
    func invalidate()
}

public protocol EventTapBackend: Sendable {
    /// Creates and enables a tap for `lane`. The callback receives every event, including
    /// `tapDisabledByTimeout` and `tapDisabledByUserInput`, and returns the event to pass
    /// on or nil to swallow it. Returns nil when the tap cannot be created.
    func makeTap(
        lane: InputLane,
        mask: CGEventMask,
        callback: @escaping @Sendable (CGEventType, CGEvent) -> CGEvent?
    ) -> (any EventTap)?
}

/// Real taps: one thread per tap, named `ai.minocorp.rig.core.input.<lane>`, running a
/// run loop with the tap source in common modes.
public struct CGEventTapBackend: EventTapBackend {
    public init() {}

    public func makeTap(
        lane: InputLane,
        mask: CGEventMask,
        callback: @escaping @Sendable (CGEventType, CGEvent) -> CGEvent?
    ) -> (any EventTap)? {
        let tap = CGEventTapThread(lane: lane, mask: mask, callback: callback)
        return tap.start() ? tap : nil
    }
}

final class CGEventTapThread: EventTap, @unchecked Sendable {
    private let lane: InputLane
    private let mask: CGEventMask
    private let callback: @Sendable (CGEventType, CGEvent) -> CGEvent?
    private let lock = NSLock()
    private var port: CFMachPort?
    private var runLoop: CFRunLoop?
    private var source: CFRunLoopSource?
    private var invalidated = false

    init(lane: InputLane, mask: CGEventMask, callback: @escaping @Sendable (CGEventType, CGEvent) -> CGEvent?) {
        self.lane = lane
        self.mask = mask
        self.callback = callback
    }

    /// Starts the thread and waits up to two seconds for the tap. False if creation failed.
    /// The thread closure holds `self` until its run loop exits, which keeps the unretained
    /// refcon in the C callback valid.
    func start() -> Bool {
        let created = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            let userInfo = Unmanaged.passUnretained(self).toOpaque()
            guard let port = CGEvent.tapCreate(
                tap: .cghidEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: { _, type, event, refcon in
                    guard let refcon else { return Unmanaged.passUnretained(event) }
                    let tap = Unmanaged<CGEventTapThread>.fromOpaque(refcon).takeUnretainedValue()
                    guard let out = tap.callback(type, event) else { return nil }
                    return Unmanaged.passUnretained(out)
                },
                userInfo: userInfo
            ) else {
                created.signal()
                return
            }
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
            let runLoop = CFRunLoopGetCurrent()
            let proceed = lock.withLock { () -> Bool in
                guard !invalidated else { return false }
                self.port = port
                self.source = source
                self.runLoop = runLoop
                self.created = true
                return true
            }
            guard proceed else {
                CFMachPortInvalidate(port)
                created.signal()
                return
            }
            CFRunLoopAddSource(runLoop, source, .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            created.signal()
            CFRunLoopRun()
            CFRunLoopRemoveSource(runLoop, source, .commonModes)
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        thread.name = RigQueueLabel.core("input.\(lane.rawValue)")
        thread.qualityOfService = .userInteractive
        thread.start()
        if created.wait(timeout: .now() + 2) == .timedOut {
            invalidate()
            return false
        }
        return lock.withLock { self.created }
    }

    private var created = false

    func enable() {
        let port = lock.withLock { self.port }
        if let port {
            CGEvent.tapEnable(tap: port, enable: true)
        }
    }

    func invalidate() {
        let (port, runLoop) = lock.withLock { () -> (CFMachPort?, CFRunLoop?) in
            invalidated = true
            let values = (self.port, self.runLoop)
            self.port = nil
            self.runLoop = nil
            self.source = nil
            return values
        }
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
        }
        if let runLoop {
            CFRunLoopStop(runLoop)
        }
    }
}
