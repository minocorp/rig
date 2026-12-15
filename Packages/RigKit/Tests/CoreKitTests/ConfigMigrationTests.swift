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
        #expect(cfg.schemaVersion == 3)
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
        #expect(cfg.schemaVersion == 3)
        #expect(cfg.enabledModules == [RigModuleID.macosTweaks])
        #expect(cfg.modules["quickToggles"] == nil)
        #expect(cfg.modules[RigModuleID.macosTweaks] == ["finderCopyPathEnabled": .bool(false)])
        #expect(cfg.modules[RigModuleID.windowManager] == ["snapOnDrag": .bool(true)])
    }

    @Test func currentVersionIsLeftAlone() {
        let cfg = ConfigStore.migrateIfNeeded(RigConfig(schemaVersion: 3))
        #expect(cfg.modules.isEmpty)
        #expect(cfg.schemaVersion == 3)
    }

    @Test func newerVersionIsNotLowered() {
        let cfg = ConfigStore.migrateIfNeeded(RigConfig(schemaVersion: 9))
        #expect(cfg.schemaVersion == 9)
        #expect(cfg.modules.isEmpty)
    }
}
