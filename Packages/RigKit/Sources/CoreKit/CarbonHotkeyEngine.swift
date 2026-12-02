import Foundation
import PlatformCBridge

@MainActor
public final class CarbonHotkeyEngine {
    private struct Registration {
        let id: UInt32
        let spec: HotkeySpec
        let handler: @MainActor () -> Void
        var ref: UnsafeMutableRawPointer?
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

    public func register(spec: HotkeySpec, handler: @escaping @MainActor () -> Void) -> UInt32? {
        let id = nextID
        nextID &+= 1
        if nextID == 0 { nextID = 1 }

        var ref: UnsafeMutableRawPointer? = nil
        if !isSuspended {
            ref = RigCarbonRegisterHotKey(id, spec.keyCode, spec.carbonModifiers)
            guard ref != nil else { return nil }
        }
        registrations[id] = Registration(id: id, spec: spec, handler: handler, ref: ref)
        return id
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

    public func resume() {
        guard isSuspended else { return }
        isSuspended = false
        for id in registrations.keys {
            guard let reg = registrations[id] else { continue }
            registrations[id]?.ref = RigCarbonRegisterHotKey(reg.id, reg.spec.keyCode, reg.spec.carbonModifiers)
        }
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
