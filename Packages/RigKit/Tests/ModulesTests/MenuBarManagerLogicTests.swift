import CoreGraphics
import Foundation
import Testing
@testable import MenuBarManager

struct MenuBarItemMatchTests {
    private struct Node: Equatable {
        var title: String
        var kids: [Node] = []
    }

    private func resolve(_ path: [Int], _ title: String, in top: [Node]) -> Node? {
        MenuBarItemMatch.resolve(path: path, title: title, top: top, children: { $0.kids }, titleOf: { $0.title })
    }

    @Test func pathWithTheSameTitleWins() {
        let top = [Node(title: "Wi-Fi"), Node(title: "Battery")]
        #expect(resolve([1], "Battery", in: top)?.title == "Battery")
    }

    @Test func movedItemIsFoundByTitle() {
        let top = [Node(title: "Battery"), Node(title: "Wi-Fi")]
        #expect(resolve([1], "Battery", in: top)?.title == "Battery")
    }

    @Test func itemInsideAGroupIsFoundByTitle() {
        let top = [Node(title: "", kids: [Node(title: "Clock"), Node(title: "Focus")])]
        #expect(resolve([0, 0], "Focus", in: top)?.title == "Focus")
    }

    @Test func unmatchedTitleNeverPressesAnotherItem() {
        // M12: the item at the old index now belongs to someone else.
        let top = [Node(title: "Wi-Fi"), Node(title: "Sound")]
        #expect(resolve([1], "Battery", in: top) == nil)
    }

    @Test func untitledItemFallsBackToItsIndex() {
        let top = [Node(title: ""), Node(title: "")]
        #expect(resolve([1], "", in: top) == Node(title: ""))
        #expect(resolve([5], "", in: top) == nil)
    }
}

struct MenuBarScanCacheTests {
    private func item(_ pid: pid_t, _ title: String) -> MenuBarExtraItem {
        MenuBarExtraItem(
            ownerPID: pid,
            ownerName: "App \(pid)",
            bundleIdentifier: "app.\(pid)",
            title: title,
            identifier: nil,
            path: [0],
            frame: CGRect(x: 0, y: 0, width: 24, height: 24)
        )
    }

    @Test func unresponsiveAppKeepsItsItemsAndBacksOff() {
        var cache = MenuBarScanCache()
        _ = cache.merge([10: .items([item(10, "A")])], alive: [10], now: 0)

        let items = cache.merge([10: .unresponsive], alive: [10], now: 100)
        #expect(items.map(\.title) == ["A"])
        #expect(cache.pidsToSkip(now: 104) == [10])
        #expect(cache.pidsToSkip(now: 105.1).isEmpty)

        _ = cache.merge([10: .unresponsive], alive: [10], now: 110)
        #expect(cache.pidsToSkip(now: 124) == [10])
        #expect(cache.pidsToSkip(now: 125.1).isEmpty)
    }

    @Test func backoffStopsGrowingAtFiveMinutes() {
        var cache = MenuBarScanCache()
        for step in 0..<8 {
            _ = cache.merge([1: .unresponsive], alive: [1], now: Double(step) * 1000)
        }
        #expect(cache.pidsToSkip(now: 7000 + 299) == [1])
        #expect(cache.pidsToSkip(now: 7000 + 301).isEmpty)
    }

    @Test func answerResetsTheBackoff() {
        var cache = MenuBarScanCache()
        _ = cache.merge([1: .unresponsive], alive: [1], now: 0)
        let items = cache.merge([1: .items([item(1, "New")])], alive: [1], now: 10)
        #expect(items.map(\.title) == ["New"])
        #expect(cache.pidsToSkip(now: 10).isEmpty)
        #expect(cache.entries[1]?.failures == 0)
    }

    @Test func skippedAppsUseCachedItemsAndDeadAppsAreForgotten() {
        var cache = MenuBarScanCache()
        _ = cache.merge([1: .items([item(1, "One")]), 2: .items([item(2, "Two")])], alive: [1, 2], now: 0)

        let items = cache.merge([:], alive: [1], now: 1)
        #expect(items.map(\.title) == ["One"])
        #expect(cache.entries[2] == nil)
    }

    @Test func appWithNoItemsClearsItsCache() {
        var cache = MenuBarScanCache()
        _ = cache.merge([1: .items([item(1, "One")])], alive: [1], now: 0)
        #expect(cache.merge([1: .noItems], alive: [1], now: 1).isEmpty)
    }
}

struct MenuBarAssertionCheckTests {
    @Test func rearmsOnlyWhenTheAgentRestarted() {
        #expect(MenuBarAssertionCheck.needsRearm(armedAgentPID: 100, currentAgentPID: 200))
        #expect(!MenuBarAssertionCheck.needsRearm(armedAgentPID: 100, currentAgentPID: 100))
        #expect(!MenuBarAssertionCheck.needsRearm(armedAgentPID: nil, currentAgentPID: 100))
        #expect(!MenuBarAssertionCheck.needsRearm(armedAgentPID: 100, currentAgentPID: nil))
    }
}

struct MenuBarManagerConfigTests {
    @Test func sanitizesTheCollapseDelay() {
        var config = MenuBarManagerConfig()
        config.autoCollapseSeconds = .nan
        #expect(config.sanitized().autoCollapseSeconds == 10)
        config.autoCollapseSeconds = .infinity
        #expect(config.sanitized().autoCollapseSeconds == 3600)
        config.autoCollapseSeconds = 1e30
        #expect(config.sanitized().autoCollapseSeconds == 3600)
        config.autoCollapseSeconds = -4
        #expect(config.sanitized().autoCollapseSeconds == 0)
    }

    @Test func dedupesVisibleApps() {
        var config = MenuBarManagerConfig()
        config.visibleApps = ["b", "a", "", "b"]
        #expect(config.sanitized().visibleApps == ["a", "b"])
    }

    @Test func badValuesFallBackPerKey() throws {
        let json = #"{"autoCollapseSeconds": "soon", "hoverReveal": true, "visibleApps": ["x"]}"#
        let config = try JSONDecoder().decode(MenuBarManagerConfig.self, from: Data(json.utf8))
        #expect(config.autoCollapseSeconds == 10)
        #expect(config.hoverReveal)
        #expect(config.visibleApps == ["x"])
    }
}
