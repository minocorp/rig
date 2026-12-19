// swift-tools-version: 6.0
import PackageDescription

/// One SwiftPM target per module folder, so crash attribution (§2.3 of the
/// reliability design) can map code addresses back to a single module.
let moduleNames = [
    "WindowManager",
    "WindowSwitcher",
    "ScreenCapture",
    "Clipboard",
    "AudioControl",
    "DisplayControl",
    "KeepAwake",
    "MenuBarManager",
    "SystemMonitor",
    "InputControl",
    "MacOSTweaks",
    "AppUninstaller"
]

/// Module targets that exist only for development. Their sources are wrapped in
/// `#if DEBUG`, so Release builds link an empty object, and ModuleRegistry registers them
/// only in Debug builds.
let debugModuleNames = [
    "CrashLab"
]

let moduleFrameworks: [LinkerSetting] = [
    .linkedFramework("ScreenCaptureKit"),
    .linkedFramework("CoreAudio"),
    .linkedFramework("AudioToolbox"),
    .linkedFramework("AVFoundation"),
    .linkedFramework("Vision"),
    .linkedFramework("IOKit")
]

let moduleTargets: [Target] = (moduleNames + debugModuleNames).map { name in
    .target(
        name: name,
        dependencies: ["PlatformCBridge", "RigIPC", "CoreKit", "CoreUI"],
        path: "Sources/Modules/\(name)",
        swiftSettings: [
            .swiftLanguageMode(.v6)
        ],
        linkerSettings: moduleFrameworks
    )
}

let package = Package(
    name: "RigKit",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "PlatformCBridge", targets: ["PlatformCBridge"]),
        .library(name: "RigIPC", targets: ["RigIPC"]),
        .library(name: "RecoveryKit", targets: ["RecoveryKit"]),
        .library(name: "CoreKit", targets: ["CoreKit"]),
        .library(name: "CoreUI", targets: ["CoreUI"]),
        .library(name: "Modules", targets: ["Modules"])
    ],
    targets: [
        .target(
            name: "PlatformCBridge",
            path: "Sources/PlatformCBridge",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("Carbon"),
                .linkedFramework("IOKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Security")
            ]
        ),
        .target(
            name: "RigIPC",
            path: "Sources/RigIPC",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // Foundation-only code shared by CoreKit and RigSupervisor: the effects journal,
        // runtime paths, queue labels, the crash ledger, .ips parsing, crash attribution
        // and the recovery policy (§2.3, §2.4, §5.2).
        .target(
            name: "RecoveryKit",
            path: "Sources/RecoveryKit",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "CoreKit",
            dependencies: ["PlatformCBridge", "RigIPC", "RecoveryKit"],
            path: "Sources/CoreKit",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "CoreUI",
            dependencies: ["CoreKit"],
            path: "Sources/CoreUI",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // The umbrella the app imports. It holds only ModuleRegistry.swift and
        // depends on every module target, so `import Modules` keeps working.
        .target(
            name: "Modules",
            dependencies: ["CoreKit"] + (moduleNames + debugModuleNames).map { .target(name: $0) },
            path: "Sources/Modules",
            exclude: moduleNames + debugModuleNames,
            sources: ["ModuleRegistry.swift"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "CoreKitTests",
            dependencies: ["CoreKit"],
            path: "Tests/CoreKitTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "RecoveryKitTests",
            dependencies: ["RecoveryKit"],
            path: "Tests/RecoveryKitTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "ModulesTests",
            dependencies: ["Modules", "MenuBarManager", "Clipboard", "KeepAwake", "InputControl", "MacOSTweaks", "AppUninstaller"],
            path: "Tests/ModulesTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "ScreenCaptureTests",
            dependencies: ["ScreenCapture", "CoreKit"],
            path: "Tests/ScreenCaptureTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        // Pure logic of AudioControl and SystemMonitor (A1–A8).
        .testTarget(
            name: "AudioMonitorTests",
            dependencies: ["AudioControl", "SystemMonitor", "CoreKit", "PlatformCBridge"],
            path: "Tests/AudioMonitorTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ] + moduleTargets
)

// Pure logic of the window modules (snap geometry, snap memory, switcher key handling and
// ordering). A separate target so the module ports can be merged independently.
package.targets.append(
    .testTarget(
        name: "WindowModulesTests",
        dependencies: ["WindowManager", "WindowSwitcher", "CoreKit"],
        path: "Tests/WindowModulesTests",
        swiftSettings: [
            .swiftLanguageMode(.v6)
        ]
    )
)
