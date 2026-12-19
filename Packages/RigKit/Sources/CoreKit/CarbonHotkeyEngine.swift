import Foundation
import PlatformCBridge

@MainActor
public final class CarbonHotkeyEngine {
    private struct Registration {
        let id: UInt32
        let spec: HotkeySpec
        let handler: @MainActor () -> Void
        var ref: UnsafeMutableRawPointer?
        /// RegisterEventHotKey refused the combination, usually because another app owns it.
        var failed: Bool
    }

    private var nextID: UInt32 = 1
    private var registrations: [UInt32: Registration] = [:]
    private var isSuspended: Bool = false

    public init() {
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        _ = RigCarbonInstallHandler({ hotkeyID, userData in
            guard let userData else { return }
            let engine = Unmanaged<CarbonHotkeyEngine>.fromOpaque(userData).takeUnretainedValue()
            Task { @MainActor in
                engine.dispatch(id: hotkeyID)
            }
        }, selfPtr)
    }

    /// Registers a hotkey and returns its ID. A refused registration is kept (and retried on
    /// `resume()`); `didFail(_:)` reports it so the UI can show the conflict (K13).
    @discardableResult
    public func register(spec: HotkeySpec, handler: @escaping @MainActor () -> Void) -> UInt32 {
        let id = nextID
        nextID &+= 1
        if nextID == 0 { nextID = 1 }

        var ref: UnsafeMutableRawPointer? = nil
        var failed = false
        if !isSuspended {
            ref = RigCarbonRegisterHotKey(id, spec.keyCode, spec.carbonModifiers)
            failed = ref == nil
        }
        if failed {
            RigLog.core.error("hotkey \(spec.displayString, privacy: .public) could not be registered; another app may own it")
        }
        registrations[id] = Registration(id: id, spec: spec, handler: handler, ref: ref, failed: failed)
        return id
    }

    public func didFail(_ id: UInt32) -> Bool {
        registrations[id]?.failed ?? false
    }

    public func unregister(id: UInt32) {
        guard let reg = registrations.removeValue(forKey: id) else { return }
        if let ref = reg.ref {
            RigCarbonUnregisterHotKey(ref)
        }
    }

    public func unregisterAll() {
        for reg in registrations.values {
            if let ref = reg.ref {
                RigCarbonUnregisterHotKey(ref)
            }
        }
        registrations.removeAll()
    }

    public func suspend() {
        guard !isSuspended else { return }
        isSuspended = true
        for id in registrations.keys {
            if let ref = registrations[id]?.ref {
                RigCarbonUnregisterHotKey(ref)
                registrations[id]?.ref = nil
            }
        }
    }

    /// Registers everything again and returns the IDs that failed.
    @discardableResult
    public func resume() -> Set<UInt32> {
        guard isSuspended else { return Set(registrations.values.filter(\.failed).map(\.id)) }
        isSuspended = false
        var failures: Set<UInt32> = []
        for id in registrations.keys {
            guard let reg = registrations[id] else { continue }
            let ref = RigCarbonRegisterHotKey(reg.id, reg.spec.keyCode, reg.spec.carbonModifiers)
            registrations[id]?.ref = ref
            registrations[id]?.failed = ref == nil
            if ref == nil {
                failures.insert(id)
            }
        }
        return failures
    }

    public func shutdown() {
        unregisterAll()
        RigCarbonUninstallHandler()
    }

    private func dispatch(id: UInt32) {
        guard !isSuspended, let reg = registrations[id] else { return }
        reg.handler()
    }
}
