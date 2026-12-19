#if DEBUG
/// Crash Lab (§11.3) actions by name, so the app's debug triggers (a distributed
/// notification and `--crash-lab <action>`) run the same code as its buttons without
/// importing the module. Compiled out of Release builds.
@MainActor
public protocol CrashLabActionPerforming: AnyObject {
    static var crashLabActionNames: [String] { get }
    /// False when the name is unknown or the module is not running.
    func performCrashLabAction(named name: String) async -> Bool
}
#endif
