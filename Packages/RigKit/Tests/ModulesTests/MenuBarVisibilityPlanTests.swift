import Foundation
import CoreGraphics
import Testing
@testable import MenuBarManager

struct MenuBarVisibilityPlanTests {
    private func item(_ bundle: String?, x: CGFloat, index: Int = 0) -> MenuBarExtraItem {
        MenuBarExtraItem(
            ownerPID: 100,
            ownerName: bundle ?? "Tool",
            bundleIdentifier: bundle,
            title: "",
            identifier: nil,
            path: [index],
            frame: CGRect(x: x, y: 0, width: 24, height: 24)
        )
    }

    @Test func keepsAppsRightOfTheDivider() {
        let visible = MenuBarVisibilityPlan.visibleApps(
            items: [item("left.app", x: 100), item("right.app", x: 600)],
            dividerMidX: 400,
            previouslyVisible: [],
            ownBundleIdentifier: "ai.minocorp.rig"
        )
        #expect(visible == ["right.app", "ai.minocorp.rig"])
    }

    @Test func appWithAnItemOnEachSideStaysVisible() {
        let visible = MenuBarVisibilityPlan.visibleApps(
            items: [item("split.app", x: 100, index: 0), item("split.app", x: 600, index: 1)],
            dividerMidX: 400,
            previouslyVisible: [],
            ownBundleIdentifier: nil
        )
        #expect(visible == ["split.app"])
    }

    @Test func appNotRunningKeepsItsPlace() {
        let visible = MenuBarVisibilityPlan.visibleApps(
            items: [item("right.app", x: 600)],
            dividerMidX: 400,
            previouslyVisible: ["later.app"],
            ownBundleIdentifier: nil
        )
        #expect(visible == ["right.app", "later.app"])
    }

    @Test func appMovedLeftOfTheDividerIsHidden() {
        let visible = MenuBarVisibilityPlan.visibleApps(
            items: [item("moved.app", x: 100)],
            dividerMidX: 400,
            previouslyVisible: ["moved.app"],
            ownBundleIdentifier: nil
        )
        #expect(visible.isEmpty)
    }

    @Test func itemsWithoutABundleCannotBeKept() {
        let visible = MenuBarVisibilityPlan.visibleApps(
            items: [item(nil, x: 600)],
            dividerMidX: 400,
            previouslyVisible: [],
            ownBundleIdentifier: nil
        )
        #expect(visible.isEmpty)
    }

    @Test func systemItemsAreNotAddedAsApps() {
        let visible = MenuBarVisibilityPlan.visibleApps(
            items: [item("com.apple.MenuBarAgent", x: 600)],
            dividerMidX: 400,
            previouslyVisible: [],
            ownBundleIdentifier: nil
        )
        #expect(visible.isEmpty)
    }

    @Test func applicationsFolderCheck() {
        let folders = [URL(fileURLWithPath: "/Applications")]
        #expect(MenuBarHidingMethod.isInApplicationsFolder(URL(fileURLWithPath: "/Applications/Rig.app"), applicationFolders: folders))
        #expect(MenuBarHidingMethod.isInApplicationsFolder(URL(fileURLWithPath: "/Applications/Setapp/Rig.app"), applicationFolders: folders))
        #expect(!MenuBarHidingMethod.isInApplicationsFolder(URL(fileURLWithPath: "/Users/someone/Downloads/Rig.app"), applicationFolders: folders))
        #expect(!MenuBarHidingMethod.isInApplicationsFolder(URL(fileURLWithPath: "/Applications Old/Rig.app"), applicationFolders: folders))
    }

    @Test func keepsEverySystemItem() {
        // The clock (2) and Control Center (8) on macOS 27.2.
        #expect(MenuBarVisibilityPlan.allSystemItems.contains(2))
        #expect(MenuBarVisibilityPlan.allSystemItems.contains(8))
    }
}
