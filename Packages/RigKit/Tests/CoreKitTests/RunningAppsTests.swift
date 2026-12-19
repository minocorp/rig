import AppKit
import Testing
@testable import CoreKit

@Suite("RunningApps")
struct RunningAppsTests {
    struct FakeApp {
        let pid: pid_t
        let name: String
    }

    @Test func skipsNonPositivePIDsAndKeepsTheFirstDuplicate() {
        // The 2.0-2.2 crash: several apps reported pid -1 at once.
        let apps = [
            FakeApp(pid: -1, name: "launching"),
            FakeApp(pid: -1, name: "also launching"),
            FakeApp(pid: 0, name: "zero"),
            FakeApp(pid: 42, name: "first"),
            FakeApp(pid: 42, name: "second"),
            FakeApp(pid: 7, name: "seven"),
        ]
        let index = RunningApps.index(apps, pid: { $0.pid })
        #expect(index.count == 2)
        #expect(index[42]?.name == "first")
        #expect(index[7]?.name == "seven")
        #expect(index[-1] == nil)
        #expect(index[0] == nil)
    }

    @Test func firstWinsDictionaryDoesNotTrapOnDuplicates() {
        let pairs: [(Int, String)] = [(1, "a"), (1, "b"), (2, "c")]
        let dictionary = Dictionary(firstWins: pairs)
        #expect(dictionary == [1: "a", 2: "c"])
    }

    @Test @MainActor func liveRunningApplicationsHavePositivePIDs() {
        let byPID = RunningApps.byPID()
        #expect(byPID.keys.allSatisfy { $0 > 0 })
        let names = RunningApps.map { $0.localizedName }
        #expect(names.keys.allSatisfy { $0 > 0 })
    }
}
