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

let moduleFrameworks: [LinkerSetting] = [
    .linkedFramework("ScreenCaptureKit"),
    .linkedFramework("CoreAudio"),
    .linkedFramework("AudioToolbox"),
    .linkedFramework("AVFoundation"),
    .linkedFramework("Vision"),
    .linkedFramework("IOKit")
]

let moduleTargets: [Target] = moduleNames.map { name in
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
        .target(
            name: "CoreKit",
            dependencies: ["PlatformCBridge", "RigIPC"],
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
            dependencies: ["CoreKit"] + moduleNames.map { .target(name: $0) },
            path: "Sources/Modules",
            exclude: moduleNames,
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
