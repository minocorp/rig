// swift-tools-version: 6.0
import PackageDescription

// UX redesign mockups (docs/design/2026-12-ux). Not part of the app build.
let package = Package(
    name: "RigUXMockups",
    platforms: [.macOS("26.0")],
    dependencies: [.package(path: "../../Packages/RigKit")],
    targets: [
        // Today's screens, rendered from the app's own view files (see render.sh).
        .executableTarget(name: "Current", dependencies: [
            .product(name: "Modules", package: "RigKit"),
            .product(name: "CoreKit", package: "RigKit"),
            .product(name: "CoreUI", package: "RigKit"),
        ]),
        .executableTarget(name: "Proposed", dependencies: [
            .product(name: "CoreKit", package: "RigKit"),
            .product(name: "CoreUI", package: "RigKit"),
        ]),
    ]
)
