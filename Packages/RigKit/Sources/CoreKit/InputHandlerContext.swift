import Foundation

/// Marks the current thread as running an input-lane handler (§4). AXClient and XPCClient
/// assert against it in Debug builds: a tap handler must read a prepared snapshot and
/// return, never make a cross-process call (§11.1 handler rules).
public enum InputHandlerContext {
    private static let key: pthread_key_t = {
        var key = pthread_key_t()
        pthread_key_create(&key, nil)
        return key
    }()

    public static var isActive: Bool {
        pthread_getspecific(key) != nil
    }

    static func enter() {
        pthread_setspecific(key, UnsafeRawPointer(bitPattern: 1))
    }

    static func exit() {
        pthread_setspecific(key, nil)
    }
}
