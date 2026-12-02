import Foundation
import PlatformCBridge

@MainActor
public final class CarbonHotkeyEngine {
    private var nextID: UInt32 = 1
    private var refs: [UInt32: UnsafeMutableRawPointer] = [:]
    private var handlers: [UInt32: @MainActor () -> Void] = [:]
    private var installed = false

    public init() {}

    private func ensureInstalled() {
        guard !installed else { return }
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        installed = RigCarbonInstallHandler({ hotkeyID, userData in
            guard let userData else { return }
            let engine = Unmanaged<CarbonHotkeyEngine>.fromOpaque(userData).takeUnretainedValue()
            Task { @MainActor in
                engine.fire(hotkeyID: hotkeyID)
            }
        }, pointer)
    }

    private func fire(hotkeyID: UInt32) {
        handlers[hotkeyID]?()
    }

    @discardableResult
    public func register(spec: HotkeySpec, handler: @escaping @MainActor () -> Void) -> UInt32? {
        ensureInstalled()
        let id = nextID
        nextID &+= 1
        guard let ref = RigCarbonRegisterHotKey(id, spec.keyCode, spec.carbonModifiers) else {
            return nil
        }
        refs[id] = ref
        handlers[id] = handler
        return id
    }

    public func unregister(id: UInt32) {
        if let ref = refs.removeValue(forKey: id) {
            RigCarbonUnregisterHotKey(ref)
        }
        handlers.removeValue(forKey: id)
    }

    public func unregisterAll() {
        for (_, ref) in refs {
            RigCarbonUnregisterHotKey(ref)
        }
        refs.removeAll()
        handlers.removeAll()
    }
}
