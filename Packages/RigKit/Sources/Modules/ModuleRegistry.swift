import CoreKit

@MainActor
public enum RigModules {
    public static func all() -> [any UtilityModule] {
        [
            WindowManagerModule(),
            WindowSwitcherModule(),
            MenuBarManagerModule(),
            SystemMonitorModule(),
            DisplayControlModule(),
            InputControlModule(),
            KeepAwakeModule(),
            QuickTogglesModule()
        ]
    }
}
