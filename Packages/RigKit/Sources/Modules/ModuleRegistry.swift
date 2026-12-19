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
#if DEBUG
import CrashLab
#endif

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

    /// Modules that exist only in Debug builds (Crash Lab, §11.3). Empty in Release.
    public static func debugModules() -> [any UtilityModule] {
        #if DEBUG
        [CrashLabModule()]
        #else
        []
        #endif
    }
}
