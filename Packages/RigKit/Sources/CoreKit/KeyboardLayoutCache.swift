import Carbon
import Foundation
import Synchronization

/// Key-code to character translation that is safe on any thread (§6.4, W2, D1, K5).
///
/// TIS (Text Input Sources) is not documented as thread-safe. This cache copies the
/// current ASCII-capable layout's `UCKeyboardLayout` bytes on the main thread and refreshes
/// them when the selected input source changes. Other threads, including event-tap lanes,
/// only call `UCKeyTranslate` on the copy.
public final class KeyboardLayoutCache: Sendable {
    public static let shared = KeyboardLayoutCache()

    private struct Snapshot: Sendable {
        let layout: Data
        let keyboardType: UInt32
    }

    private let snapshot = Mutex<Snapshot?>(nil)
    private let observing = Mutex(false)

    public init() {}

    /// Copies the current layout. Main thread only.
    @MainActor
    public func refresh() {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return
        }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        let next = Snapshot(layout: data, keyboardType: UInt32(LMGetKbdType()))
        snapshot.withLock { $0 = next }
    }

    /// Refreshes now and whenever the selected or enabled input sources change. Main thread only.
    @MainActor
    public func startObserving() {
        refresh()
        let alreadyObserving = observing.withLock { value -> Bool in
            let was = value
            value = true
            return was
        }
        guard !alreadyObserving else { return }
        let center = DistributedNotificationCenter.default()
        let names: [CFString?] = [kTISNotifySelectedKeyboardInputSourceChanged, kTISNotifyEnabledKeyboardInputSourcesChanged]
        for case let name? in names {
            _ = center.addObserver(
                forName: Notification.Name(name as String),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                // rig-allow: assume-isolated the observer is registered on the main queue
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
    }

    /// The character the key produces with no modifiers, uppercased (for display), or nil.
    /// Safe on any thread. Before the first `refresh()` it returns nil off the main thread.
    public func character(for keyCode: UInt32) -> String? {
        var current = snapshot.withLock { $0 }
        if current == nil, Thread.isMainThread {
            // rig-allow: assume-isolated checked Thread.isMainThread on the line above
            MainActor.assumeIsolated { refresh() }
            current = snapshot.withLock { $0 }
        }
        guard let current, keyCode <= UInt32(UInt16.max) else { return nil }
        return current.layout.withUnsafeBytes { buffer -> String? in
            guard let base = buffer.baseAddress else { return nil }
            let layout = base.assumingMemoryBound(to: UCKeyboardLayout.self)
            var deadKeyState: UInt32 = 0
            var length = 0
            var chars = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(
                layout,
                UInt16(keyCode),
                UInt16(kUCKeyActionDisplay),
                0,
                current.keyboardType,
                OptionBits(kUCKeyTranslateNoDeadKeysMask),
                &deadKeyState,
                chars.count,
                &length,
                &chars
            )
            guard status == noErr, length > 0 else { return nil }
            let string = String(utf16CodeUnits: chars, count: min(length, chars.count)).uppercased()
            return string.isEmpty ? nil : string
        }
    }
}
