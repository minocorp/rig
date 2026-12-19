import Foundation
import Sparkle
import CoreKit

@MainActor
final class SparkleUpdater {
    private var controller: SPUStandardUpdaterController?
    private let delegate = SparkleUpdaterDelegate()

    init() {
        let hasFeed = (Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String)?.isEmpty == false
        let hasPublicKey = (Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String)?.isEmpty == false
        if hasFeed && hasPublicKey {
            controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: delegate, userDriverDelegate: nil)
        }
    }

    var canCheckForUpdates: Bool {
        controller?.updater.canCheckForUpdates ?? false
    }

    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }
}

/// Marks Sparkle's install-and-relaunch quit as an update, so the supervisor neither
/// relaunches nor records it (§2.2, E2E 6).
final class SparkleUpdaterDelegate: NSObject, SPUUpdaterDelegate, Sendable {
    nonisolated func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        QuitIntent.set(.update)
    }
}
