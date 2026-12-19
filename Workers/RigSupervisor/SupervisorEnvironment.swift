import Foundation
import RecoveryKit
import RigIPC

/// Where the supervisor lives and what build it is (§2.1).
struct SupervisorEnvironment: Sendable {
    /// The Rig.app that contains this executable (`Contents/MacOS/RigSupervisor`).
    let appURL: URL
    /// CFBundleVersion of that app when the supervisor started. Sparkle may replace the
    /// bundle later; this stays the build of the running binary.
    let build: String
    let paths: RigPaths
    let locator: CrashReportLocator

    var attributionMapURL: URL {
        appURL.appendingPathComponent("Contents/Resources", isDirectory: true)
            .appendingPathComponent(CrashAttributionMap.fileName)
    }

    static func current() -> SupervisorEnvironment {
        let executable = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments.first ?? "/"))
            .resolvingSymlinksInPath()
        var url = executable
        while url.pathExtension != "app", url.pathComponents.count > 1 {
            url = url.deletingLastPathComponent()
        }
        let appURL = url.pathExtension == "app" ? url : URL(fileURLWithPath: "/Applications/Rig.app")
        let info = NSDictionary(contentsOf: appURL.appendingPathComponent("Contents/Info.plist"))
        let build = (info?["CFBundleVersion"] as? String) ?? "dev"
        return SupervisorEnvironment(
            appURL: appURL,
            build: build,
            paths: .standard,
            locator: .standard(processName: "Rig")
        )
    }
}
