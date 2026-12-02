// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RigKit",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "PlatformCBridge", targets: ["PlatformCBridge"]),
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
                .linkedFramework("AppKit")
            ]
        ),
        .target(
            name: "CoreKit",
            dependencies: ["PlatformCBridge"],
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
            dependencies: ["PlatformCBridge", "CoreKit", "CoreUI"],
            path: "Sources/Modules",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("IOKit")
            ]
        )
    ]
)
