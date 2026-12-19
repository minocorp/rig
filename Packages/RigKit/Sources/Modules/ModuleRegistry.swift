import CoreKit
import WindowManager
import WindowSwitcher
import ScreenCapture
import Clipboard
import AudioControl
import DisplayControl
import KeepAwake
import MenuBarManager
import SystemMonitor
import InputControl
import MacOSTweaks
import AppUninstaller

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
            InputControlModule(),
            MacOSTweaksModule(),
            AppUninstallerModule()
        ]
    }
}
