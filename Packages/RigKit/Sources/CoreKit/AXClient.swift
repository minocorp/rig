import AppKit
import ApplicationServices
import PlatformCBridge
import Synchronization

/// The result of an Accessibility read. A failed query is `.failed`, never an empty value,
/// so callers cannot mistake "the app did not answer" for "the app has no windows" (M1).
public enum AXRead<Value> {
    case value(Value)
    case failed(AXError)

    public var value: Value? {
        if case .value(let value) = self { return value }
        return nil
    }

    public var error: AXError? {
        if case .failed(let error) = self { return error }
        return nil
    }

    public func map<U>(_ transform: (Value) throws -> U) rethrows -> AXRead<U> {
        switch self {
        case .value(let value): return .value(try transform(value))
        case .failed(let error): return .failed(error)
        }
    }

    public func flatMap<U>(_ transform: (Value) throws -> AXRead<U>) rethrows -> AXRead<U> {
        switch self {
        case .value(let value): return try transform(value)
        case .failed(let error): return .failed(error)
        }
    }
}

extension AXRead: Sendable where Value: Sendable {}
extension AXRead: Equatable where Value: Equatable {}

/// An `AXUIElement` that always carries a messaging timeout (W4, M7). Every element an
/// `AXSession` hands out, including children read from attributes, is wrapped.
public struct AXRef: @unchecked Sendable, Hashable {
    public let element: AXUIElement

    fileprivate init(wrapping element: AXUIElement, timeout: Float) {
        AXUIElementSetMessagingTimeout(element, timeout)
        self.element = element
    }

    public static func == (lhs: AXRef, rhs: AXRef) -> Bool {
        CFEqual(lhs.element, rhs.element)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(CFHash(element))
    }

    public var pid: pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success ? pid : nil
    }
}

/// The handle AX work receives on the module's AX queue. Every read honours the
/// per-element messaging timeout and the job's overall deadline: past the deadline,
/// calls fail with `.cannotComplete` without messaging the app (W8, M11).
public struct AXSession: @unchecked Sendable {
    public let timeout: Float
    public let deadline: ContinuousClock.Instant?

    init(timeout: Float, deadline: ContinuousClock.Instant?) {
        self.timeout = timeout
        self.deadline = deadline
    }

    public var isPastDeadline: Bool {
        guard let deadline else { return false }
        return ContinuousClock.now >= deadline
    }

    public func application(_ pid: pid_t) -> AXRef {
        AXRef(wrapping: AXUIElementCreateApplication(pid), timeout: timeout)
    }

    public func systemWide() -> AXRef {
        AXRef(wrapping: AXUIElementCreateSystemWide(), timeout: timeout)
    }

    /// Wraps an element obtained elsewhere (for example from an observer callback).
    public func wrap(_ element: AXUIElement) -> AXRef {
        AXRef(wrapping: element, timeout: timeout)
    }

    public func copyValue(_ ref: AXRef, _ attribute: String) -> AXRead<CFTypeRef> {
        guard !isPastDeadline else { return .failed(.cannotComplete) }
        var raw: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(ref.element, attribute as CFString, &raw)
        guard error == .success else { return .failed(error) }
        guard let raw else { return .failed(.noValue) }
        return .value(raw)
    }

    public func string(_ ref: AXRef, _ attribute: String) -> AXRead<String> {
        copyValue(ref, attribute).flatMap { raw in
            guard CFGetTypeID(raw) == CFStringGetTypeID() else { return .failed(.illegalArgument) }
            return .value((raw as? String) ?? "")
        }
    }

    public func bool(_ ref: AXRef, _ attribute: String) -> AXRead<Bool> {
        copyValue(ref, attribute).flatMap { raw in
            guard CFGetTypeID(raw) == CFBooleanGetTypeID() else { return .failed(.illegalArgument) }
            return .value(CFBooleanGetValue(unsafeDowncast(raw, to: CFBoolean.self)))
        }
    }

    public func element(_ ref: AXRef, _ attribute: String) -> AXRead<AXRef> {
        copyValue(ref, attribute).flatMap { raw in
            guard CFGetTypeID(raw) == AXUIElementGetTypeID() else { return .failed(.illegalArgument) }
            return .value(wrap(unsafeDowncast(raw, to: AXUIElement.self)))
        }
    }

    public func elements(_ ref: AXRef, _ attribute: String) -> AXRead<[AXRef]> {
        copyValue(ref, attribute).flatMap { raw in
            guard CFGetTypeID(raw) == CFArrayGetTypeID() else { return .failed(.illegalArgument) }
            let array = unsafeDowncast(raw, to: CFArray.self)
            var result: [AXRef] = []
            for index in 0..<CFArrayGetCount(array) {
                guard let item = CFArrayGetValueAtIndex(array, index) else { continue }
                let object = Unmanaged<AnyObject>.fromOpaque(item).takeUnretainedValue()
                guard CFGetTypeID(object) == AXUIElementGetTypeID() else { continue }
                result.append(wrap(unsafeDowncast(object, to: AXUIElement.self)))
            }
            return .value(result)
        }
    }

    public func point(_ ref: AXRef, _ attribute: String = kAXPositionAttribute) -> AXRead<CGPoint> {
        axValue(ref, attribute).flatMap { value in
            var out = CGPoint.zero
            return AXValueGetValue(value, .cgPoint, &out) ? .value(out) : .failed(.illegalArgument)
        }
    }

    public func size(_ ref: AXRef, _ attribute: String = kAXSizeAttribute) -> AXRead<CGSize> {
        axValue(ref, attribute).flatMap { value in
            var out = CGSize.zero
            return AXValueGetValue(value, .cgSize, &out) ? .value(out) : .failed(.illegalArgument)
        }
    }

    public func frame(_ ref: AXRef) -> AXRead<CGRect> {
        point(ref).flatMap { origin in size(ref).map { CGRect(origin: origin, size: $0) } }
    }

    private func axValue(_ ref: AXRef, _ attribute: String) -> AXRead<AXValue> {
        copyValue(ref, attribute).flatMap { raw in
            guard CFGetTypeID(raw) == AXValueGetTypeID() else { return .failed(.illegalArgument) }
            return .value(unsafeDowncast(raw, to: AXValue.self))
        }
    }

    @discardableResult
    public func set(_ ref: AXRef, _ attribute: String, _ value: CFTypeRef) -> AXError {
        guard !isPastDeadline else { return .cannotComplete }
        return AXUIElementSetAttributeValue(ref.element, attribute as CFString, value)
    }

    @discardableResult
    public func setPosition(_ ref: AXRef, _ point: CGPoint) -> AXError {
        var value = point
        guard let ax = AXValueCreate(.cgPoint, &value) else { return .illegalArgument }
        return set(ref, kAXPositionAttribute, ax)
    }

    @discardableResult
    public func setSize(_ ref: AXRef, _ size: CGSize) -> AXError {
        var value = size
        guard let ax = AXValueCreate(.cgSize, &value) else { return .illegalArgument }
        return set(ref, kAXSizeAttribute, ax)
    }

    @discardableResult
    public func perform(_ ref: AXRef, _ action: String) -> AXError {
        guard !isPastDeadline else { return .cannotComplete }
        return AXUIElementPerformAction(ref.element, action as CFString)
    }

    public func windows(_ pid: pid_t) -> AXRead<[AXRef]> {
        elements(application(pid), kAXWindowsAttribute)
    }

    /// The app's standard windows. A failed query is `.failed`, not `[]` (M1). A window
    /// whose subrole cannot be read is counted as standard, so callers that destroy
    /// things on "no windows" err on the side of doing nothing.
    public func standardWindows(_ pid: pid_t) -> AXRead<[AXRef]> {
        windows(pid).map { all in
            all.filter { window in
                switch string(window, kAXSubroleAttribute) {
                case .value(let subrole): return subrole == kAXStandardWindowSubrole
                case .failed: return true
                }
            }
        }
    }

    public func windowID(_ ref: AXRef) -> CGWindowID? {
        var id: CGWindowID = 0
        return RigAXGetWindowID(ref.element, &id) ? id : nil
    }
}

/// Accessibility access for one module (§6.1). All work runs on the module's serial queue
/// `ai.minocorp.rig.<moduleID>.ax`, never on the main thread, and every element carries a
/// messaging timeout (0.25 s by default).
public final class AXClient: Sendable {
    public let moduleID: String
    public let queue: DispatchQueue
    public let messagingTimeout: Float
    private let hub = Mutex<AXObserverHub?>(nil)

    public init(moduleID: String, messagingTimeout: Float = 0.25) {
        self.moduleID = moduleID
        self.messagingTimeout = messagingTimeout
        self.queue = DispatchQueue(label: RigQueueLabel.module(moduleID, "ax"), qos: .userInitiated)
    }

    /// Runs `body` on the AX queue. `deadline` bounds the whole job, counted from this call.
    public func perform<T: Sendable>(
        deadline: Duration? = nil,
        _ body: @escaping @Sendable (AXSession) -> T
    ) async -> T {
        #if DEBUG
        assert(!InputHandlerContext.isActive, "AXClient used inside an input handler")
        #endif
        let session = AXSession(timeout: messagingTimeout, deadline: deadline.map { ContinuousClock.now + $0 })
        return await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
            queue.async {
                #if DEBUG
                dispatchPrecondition(condition: .notOnQueue(.main))
                #endif
                continuation.resume(returning: body(session))
            }
        }
    }

    public var isProcessTrusted: Bool {
        AXIsProcessTrusted()
    }

    /// Observes AX notifications from an app. When adding a notification fails because the
    /// app is not ready (`.cannotComplete`, `.notImplemented`), it retries after
    /// 0.5, 1, 2, 4 and 8 s (M7). `handler` runs on the module's AX observer thread.
    public func observe(
        pid: pid_t,
        notifications: [String],
        handler: @escaping @Sendable (AXRef, String) -> Void
    ) -> AXObservation {
        let hub = self.hub.withLock { value -> AXObserverHub in
            if let existing = value { return existing }
            let created = AXObserverHub(moduleID: moduleID, timeout: messagingTimeout)
            value = created
            return created
        }
        return hub.add(pid: pid, notifications: notifications, handler: handler)
    }

    /// Cancels every observation made through this client. The runtime calls it on close;
    /// the observer thread stays for the next generation.
    public func cancelAllObservations() {
        hub.withLock { $0 }?.cancelAll()
    }
}

/// A live AX observation. Cancel it, or let the runtime that owns it close.
public final class AXObservation: Sendable {
    private let onCancel: Mutex<(@Sendable () -> Void)?>

    init(onCancel: @escaping @Sendable () -> Void) {
        self.onCancel = Mutex(onCancel)
    }

    public func cancel() {
        let action = onCancel.withLock { value -> (@Sendable () -> Void)? in
            let current = value
            value = nil
            return current
        }
        action?()
    }

    deinit {
        cancel()
    }
}

/// One thread with a run loop per module, hosting its AXObservers.
final class AXObserverHub: @unchecked Sendable {
    private final class Registration {
        let pid: pid_t
        let notifications: [String]
        let handler: @Sendable (AXRef, String) -> Void
        var observer: AXObserver?
        var app: AXUIElement?
        var added: Set<String> = []
        var attempts = 0
        var cancelled = false

        init(pid: pid_t, notifications: [String], handler: @escaping @Sendable (AXRef, String) -> Void) {
            self.pid = pid
            self.notifications = notifications
            self.handler = handler
        }
    }

    private static let retryDelays: [Double] = [0.5, 1, 2, 4, 8]

    private let timeout: Float
    private let ready = DispatchSemaphore(value: 0)
    private var runLoop: CFRunLoop?
    /// Confined to the observer thread.
    private var live: [ObjectIdentifier: Registration] = [:]

    init(moduleID: String, timeout: Float) {
        self.timeout = timeout
        let thread = Thread { [unowned self] in
            self.runLoop = CFRunLoopGetCurrent()
            // A source keeps the run loop alive while no observer is installed.
            var context = CFRunLoopSourceContext()
            let keepAlive = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &context)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), keepAlive, .commonModes)
            self.ready.signal()
            CFRunLoopRun()
        }
        thread.name = RigQueueLabel.module(moduleID, "ax-observer")
        thread.qualityOfService = .userInitiated
        thread.start()
        ready.wait()
    }

    private func onThread(_ block: @escaping () -> Void) {
        guard let runLoop else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue, block)
        CFRunLoopWakeUp(runLoop)
    }

    private func onThread(after delay: Double, _ block: @escaping () -> Void) {
        guard let runLoop else { return }
        let timer = CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + delay, 0, 0, 0) { _ in
            block()
        }
        CFRunLoopAddTimer(runLoop, timer, .commonModes)
    }

    /// The returned observation holds the registration strongly until it is cancelled, and
    /// cancelling removes the notifications before the registration can go away, so the
    /// unretained refcon in the C callback never dangles.
    func add(pid: pid_t, notifications: [String], handler: @escaping @Sendable (AXRef, String) -> Void) -> AXObservation {
        let registration = Registration(pid: pid, notifications: notifications, handler: handler)
        let box = UncheckedBox(registration)
        onThread { [weak self] in
            self?.live[ObjectIdentifier(box.value)] = box.value
            self?.install(box.value)
        }
        return AXObservation { [weak self] in
            self?.onThread { self?.remove(box.value) }
        }
    }

    func cancelAll() {
        onThread { [weak self] in
            guard let self else { return }
            for registration in Array(self.live.values) {
                self.remove(registration)
            }
        }
    }

    private func install(_ registration: Registration) {
        guard !registration.cancelled, let runLoop else { return }
        if registration.observer == nil {
            var observer: AXObserver?
            let callback: AXObserverCallback = { _, element, notification, refcon in
                guard let refcon else { return }
                let registration = Unmanaged<Registration>.fromOpaque(refcon).takeUnretainedValue()
                guard !registration.cancelled else { return }
                AXUIElementSetMessagingTimeout(element, 0.25)
                registration.handler(AXRefFactory.make(element), notification as String)
            }
            guard AXObserverCreate(registration.pid, callback, &observer) == .success, let observer else {
                scheduleRetry(registration)
                return
            }
            let app = AXUIElementCreateApplication(registration.pid)
            AXUIElementSetMessagingTimeout(app, timeout)
            registration.observer = observer
            registration.app = app
            CFRunLoopAddSource(runLoop, AXObserverGetRunLoopSource(observer), .commonModes)
        }
        guard let observer = registration.observer, let app = registration.app else { return }
        let refcon = Unmanaged.passUnretained(registration).toOpaque()
        var needsRetry = false
        for name in registration.notifications where !registration.added.contains(name) {
            let error = AXObserverAddNotification(observer, app, name as CFString, refcon)
            switch error {
            case .success, .notificationAlreadyRegistered:
                registration.added.insert(name)
            case .cannotComplete, .notImplemented, .failure:
                needsRetry = true
            default:
                // Unsupported notifications will not start working later; skip them.
                registration.added.insert(name)
            }
        }
        if needsRetry {
            scheduleRetry(registration)
        }
    }

    private func scheduleRetry(_ registration: Registration) {
        guard registration.attempts < Self.retryDelays.count else {
            RigLog.core.error("AX observer for pid \(registration.pid) gave up after \(registration.attempts) retries")
            return
        }
        let delay = Self.retryDelays[registration.attempts]
        registration.attempts += 1
        onThread(after: delay) { [weak self] in self?.install(registration) }
    }

    private func remove(_ registration: Registration) {
        live[ObjectIdentifier(registration)] = nil
        guard !registration.cancelled else { return }
        registration.cancelled = true
        guard let observer = registration.observer, let app = registration.app else { return }
        for name in registration.added {
            AXObserverRemoveNotification(observer, app, name as CFString)
        }
        if let runLoop {
            CFRunLoopRemoveSource(runLoop, AXObserverGetRunLoopSource(observer), .commonModes)
        }
        registration.observer = nil
        registration.app = nil
    }
}

private enum AXRefFactory {
    static func make(_ element: AXUIElement) -> AXRef {
        AXRef(wrapping: element, timeout: 0.25)
    }
}

/// Moves a non-Sendable value across a boundary the caller has made safe by hand.
struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
