// swift-tools-version: 6.0
import PackageDescription

// Browser Live Audio: music from any app, browsers included, with bars that
// follow the beat. It runs as its own companion app next to Notchako. This
// manifest builds the engine; the service and the app are added to it as their
// own targets.
//
// The engine's sources sit in feature folders at the top of this package, so the
// target lists them by name. Every other top-level item must be in `exclude`,
// or the build warns about unhandled files. Add new top-level folders there.
let package = Package(
    name: "BrowserLiveAudio",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "BrowserLiveAudioEngine", targets: ["BrowserLiveAudioEngine"]),
    ],
    dependencies: [
        .package(path: "../../Packages/NotchakoExtensionKit"),
    ],
    targets: [
        .target(
            name: "BrowserLiveAudioEngine",
            dependencies: [
                .product(name: "BrowserLiveAudioContract", package: "NotchakoExtensionKit"),
                .product(name: "NotchakoExtensionKit", package: "NotchakoExtensionKit"),
            ],
            path: ".",
            exclude: ["Tests", "Vendor", "Scripts", "manifest.json", "README.md", "THIRD_PARTY_NOTICES.md"],
            sources: ["Capture", "Processing", "BrowserIntegration"]
        ),
        .testTarget(
            name: "BrowserLiveAudioEngineTests",
            dependencies: [
                "BrowserLiveAudioEngine",
                .product(name: "BrowserLiveAudioContract", package: "NotchakoExtensionKit"),
            ],
            path: "Tests/BrowserLiveAudioEngineTests"
        ),
    ],
    swiftLanguageModes: [.v5]
)
