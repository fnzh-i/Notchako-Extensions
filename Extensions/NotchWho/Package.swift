// swift-tools-version: 6.0
import PackageDescription

// NotchWho: an experimental on-device face check that runs as its own companion
// app, next to Notchako. This manifest builds the engine; the service and the
// app are added to it as their own targets.
//
// The engine's sources sit in feature folders at the top of this package, so the
// target lists them by name. Every other top-level item must be in `exclude`,
// or the build warns about unhandled files. Add new top-level folders there.
let package = Package(
    name: "NotchWho",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "NotchWhoEngine", targets: ["NotchWhoEngine"]),
    ],
    dependencies: [
        .package(path: "../../Packages/NotchakoExtensionKit"),
    ],
    targets: [
        .target(
            name: "NotchWhoEngine",
            dependencies: [
                .product(name: "NotchWhoContract", package: "NotchakoExtensionKit"),
                .product(name: "NotchakoExtensionKit", package: "NotchakoExtensionKit"),
            ],
            path: ".",
            exclude: ["Tests", "Models", "Documentation", "manifest.json", "README.md"],
            sources: ["Camera", "Vision", "Recognition", "Liveness", "Enrollment", "Security", "Storage", "Core", "Lifecycle"]
        ),
        .testTarget(
            name: "NotchWhoEngineTests",
            dependencies: [
                "NotchWhoEngine",
                .product(name: "NotchWhoContract", package: "NotchakoExtensionKit"),
            ],
            path: "Tests/NotchWhoEngineTests"
        ),
    ],
    swiftLanguageModes: [.v5]
)
