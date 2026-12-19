import Foundation
import os

/// Unified logging (§10.1). Every module gets `Logger(subsystem: "ai.minocorp.rig", category: <moduleID>)`
/// through its runtime; core code uses the categories below. User data (clipboard text,
/// window titles) must be logged with `privacy: .private`.
public enum RigLog {
    public static let subsystem = "ai.minocorp.rig"

    public static func logger(_ category: String) -> Logger {
        Logger(subsystem: subsystem, category: category)
    }

    public static let core = logger("core")
    public static let host = logger("host")
    public static let input = logger("input-router")
    public static let effects = logger("effects")
    public static let config = logger("config")
    public static let xpc = logger("xpc")
    public static let watchdog = logger("watchdog")
}
