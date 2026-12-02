import CoreKit

@MainActor
public enum RigModules {
    public static func all() -> [any UtilityModule] {
        [
            WindowManagerModule(),
            WindowSwitcherModule(),
            ScreenCaptureModule(),
            ClipboardModule(),
            AudioControlModule(),
            DisplayControlModule(),
            KeepAwakeModule(),
            MenuBarManagerModule(),
            SystemMonitorModule(),
            AppUninstallerModule(),
            InputControlModule(),
            MacOSTweaksModule()
        ]
    }
}
