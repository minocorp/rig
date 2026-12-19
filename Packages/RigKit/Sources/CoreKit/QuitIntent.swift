import Foundation
import Synchronization

/// Why the app is about to quit, for the supervisor's goodbye (§2.2). Code that ends the
/// app on purpose (Sparkle, the permission relaunch, logout) sets it before terminating;
/// `applicationShouldTerminate` takes it, defaulting to a user quit.
public enum QuitIntent {
    private static let pending = Mutex<RigSupervisorGoodbyeReason?>(nil)

    public static func set(_ reason: RigSupervisorGoodbyeReason) {
        pending.withLock { $0 = reason }
    }

    /// The pending reason, or `.userQuit`. Clears it.
    public static func take() -> RigSupervisorGoodbyeReason {
        pending.withLock { value in
            let reason = value ?? .userQuit
            value = nil
            return reason
        }
    }
}
