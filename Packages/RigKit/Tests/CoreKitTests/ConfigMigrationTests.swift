import Carbon.HIToolbox
import Testing
@testable import CoreKit

@Suite("Config migration")
struct ConfigMigrationTests {
    @Test func freshConfigUsesNewDefaults() {
        let cfg = RigConfig()
        #expect(cfg.schemaVersion == RigConfig.currentSchemaVersion)
        #expect(cfg.modules.isEmpty)
    }

    @Test func version2WithoutModuleSettingsKeepsOldDefaults() {
        let cfg = ConfigStore.migrateIfNeeded(RigConfig(schemaVersion: 2))
        #expect(cfg.schemaVersion == RigConfig.currentSchemaVersion)
        #expect(cfg.modules[RigModuleID.windowManager] == ["snapOnDrag": .bool(true)])
        #expect(cfg.modules[RigModuleID.macosTweaks] == ["finderCopyPathEnabled": .bool(true)])
    }

    @Test func version2KeepsChosenValuesAndOtherKeys() {
        let old = RigConfig(schemaVersion: 2, modules: [
            RigModuleID.windowManager: ["snapOnDrag": .bool(false), "gap": .number(4)],
            RigModuleID.macosTweaks: ["cmdQGuardEnabled": .bool(false)],
        ])
        let cfg = ConfigStore.migrateIfNeeded(old)
        #expect(cfg.modules[RigModuleID.windowManager] == ["snapOnDrag": .bool(false), "gap": .number(4)])
        #expect(cfg.modules[RigModuleID.macosTweaks] == ["cmdQGuardEnabled": .bool(false), "finderCopyPathEnabled": .bool(true)])
    }

    @Test func version1MovesQuickTogglesThenKeepsOldDefaults() {
        let old = RigConfig(schemaVersion: 1, enabledModules: ["quickToggles"], modules: [
            "quickToggles": ["finderCopyPathEnabled": .bool(false)],
        ])
        let cfg = ConfigStore.migrateIfNeeded(old)
        #expect(cfg.schemaVersion == RigConfig.currentSchemaVersion)
        #expect(cfg.enabledModules == [RigModuleID.macosTweaks])
        #expect(cfg.modules["quickToggles"] == nil)
        #expect(cfg.modules[RigModuleID.macosTweaks] == ["finderCopyPathEnabled": .bool(false)])
        #expect(cfg.modules[RigModuleID.windowManager] == ["snapOnDrag": .bool(true)])
    }

    @Test func currentVersionIsLeftAlone() {
        let cfg = ConfigStore.migrateIfNeeded(RigConfig(schemaVersion: RigConfig.currentSchemaVersion))
        #expect(cfg.hotkeys.isEmpty)
        #expect(cfg.modules.isEmpty)
        #expect(cfg.schemaVersion == RigConfig.currentSchemaVersion)
    }

    @Test func newerVersionIsNotLowered() {
        let cfg = ConfigStore.migrateIfNeeded(RigConfig(schemaVersion: 9))
        #expect(cfg.schemaVersion == 9)
        #expect(cfg.modules.isEmpty)
    }

    // MARK: Version 4: the sixths lost their default shortcuts

    private func spec(_ key: Int, _ modifiers: [String] = ["control", "option", "shift"]) -> HotkeyBinding {
        .assigned(HotkeySpec(keyCode: UInt32(key), modifiers: modifiers))
    }

    @Test func version3ClearsOnlyTheSixthsAnotherEnabledModuleUses() {
        let cfg = ConfigStore.migrateIfNeeded(RigConfig(
            schemaVersion: 3,
            enabledModules: [RigModuleID.windowManager, RigModuleID.keepAwake],
            hotkeys: [
                "windowManager.bottomCenterSixth": spec(kVK_ANSI_K),
                "windowManager.topRightSixth": spec(kVK_ANSI_O),
                "windowManager.topLeftSixth": spec(kVK_ANSI_U),
                "keepAwake.toggle": spec(kVK_ANSI_K),
                "screenCapture.ocr": spec(kVK_ANSI_O),
            ]
        ))
        #expect(cfg.hotkeys["windowManager.bottomCenterSixth"] == .cleared)
        #expect(cfg.hotkeys["keepAwake.toggle"] == spec(kVK_ANSI_K))
        // Screen Capture is off, so nothing else uses these keys.
        #expect(cfg.hotkeys["windowManager.topRightSixth"] == spec(kVK_ANSI_O))
        #expect(cfg.hotkeys["windowManager.topLeftSixth"] == spec(kVK_ANSI_U))
    }

    @Test func version3KeepsSixthsTheUserChanged() {
        let cfg = ConfigStore.migrateIfNeeded(RigConfig(
            schemaVersion: 3,
            enabledModules: [RigModuleID.windowManager, RigModuleID.keepAwake],
            hotkeys: [
                "windowManager.bottomCenterSixth": spec(kVK_ANSI_X),
                "windowManager.topLeftSixth": .cleared,
                "keepAwake.toggle": spec(kVK_ANSI_K),
            ]
        ))
        #expect(cfg.hotkeys["windowManager.bottomCenterSixth"] == spec(kVK_ANSI_X))
        #expect(cfg.hotkeys["windowManager.topLeftSixth"] == .cleared)
    }

    @Test func version3KeepsTheSixthWhenTheOtherShortcutMoved() {
        let cfg = ConfigStore.migrateIfNeeded(RigConfig(
            schemaVersion: 3,
            enabledModules: [RigModuleID.windowManager, RigModuleID.keepAwake],
            hotkeys: ["keepAwake.toggle": spec(kVK_ANSI_X)]
        ))
        #expect(cfg.hotkeys["windowManager.bottomCenterSixth"] == spec(kVK_ANSI_K))
    }

    /// Defaults reach the file only with the next save, so an old file may lack them.
    @Test func version3WithoutSavedShortcutsKeepsTheOldDefaults() {
        let cfg = ConfigStore.migrateIfNeeded(RigConfig(schemaVersion: 3, enabledModules: [RigModuleID.keepAwake]))
        #expect(cfg.hotkeys["windowManager.topLeftSixth"] == spec(kVK_ANSI_U))
        #expect(cfg.hotkeys["windowManager.bottomCenterSixth"] == .cleared)
        #expect(cfg.hotkeys["keepAwake.toggle"] == nil)
    }
}
