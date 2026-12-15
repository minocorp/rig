// swift-tools-version: 6.0
import PackageDescription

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
        .target(
            name: "Modules",
            dependencies: ["PlatformCBridge", "RigIPC", "CoreKit", "CoreUI"],
            path: "Sources/Modules",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Vision"),
                .linkedFramework("IOKit")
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
            dependencies: ["Modules"],
            path: "Tests/ModulesTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
