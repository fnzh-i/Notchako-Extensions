// swift-tools-version: 6.0
import PackageDescription

// NotchWho: an experimental on-device face check that runs as its own companion
// app, next to Notchako.
//
// Three layers, each its own target:
// - NotchWhoEngine: camera, Vision, Core ML, liveness, enrollment, the profile.
// - NotchWhoService: the connection to Notchako and the app's lifecycle rules.
//   No SwiftUI, no window and no camera, so all of it runs in tests.
// - NotchWho: the app itself (entry point, window, menu). AppKit and SwiftUI live here.
//
// Every target sits at the top of this package (`path: "."`), so each one lists
// its own folders in `sources`. Every other top-level item must be listed in
// `topLevel`, so the other targets exclude it, or the build warns about
// unhandled files. Only list items that exist: a missing one warns too.
let topLevel = ["Camera", "Vision", "Recognition", "Liveness", "Enrollment", "Security", "Storage", "Core", "Lifecycle",
                "Service", "App", "Tests", "Models", "Documentation", "Resources",
                "manifest.json", "README.md", "known-limitations.md"]

func excluding(_ sources: [String]) -> [String] {
    topLevel.filter { !sources.contains($0) }
}

let engineSources = ["Camera", "Vision", "Recognition", "Liveness", "Enrollment", "Security", "Storage", "Core", "Lifecycle"]

let package = Package(
    name: "NotchWho",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "NotchWho", targets: ["NotchWho"]),
        .library(name: "NotchWhoEngine", targets: ["NotchWhoEngine"]),
        .library(name: "NotchWhoService", targets: ["NotchWhoService"]),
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
            exclude: excluding(engineSources),
            sources: engineSources
        ),
        .target(
            name: "NotchWhoService",
            dependencies: [
                "NotchWhoEngine",
                .product(name: "NotchakoExtensionKit", package: "NotchakoExtensionKit"),
                .product(name: "NotchakoExtensionRuntime", package: "NotchakoExtensionKit"),
                .product(name: "NotchWhoContract", package: "NotchakoExtensionKit"),
            ],
            path: ".",
            exclude: excluding(["Service"]),
            sources: ["Service"]
        ),
        .executableTarget(
            name: "NotchWho",
            dependencies: [
                "NotchWhoService",
                "NotchWhoEngine",
                .product(name: "NotchakoExtensionRuntime", package: "NotchakoExtensionKit"),
                .product(name: "NotchakoExtensionKit", package: "NotchakoExtensionKit"),
                .product(name: "NotchWhoContract", package: "NotchakoExtensionKit"),
            ],
            path: ".",
            exclude: excluding(["App"]),
            sources: ["App"]
        ),
        .testTarget(
            name: "NotchWhoEngineTests",
            dependencies: [
                "NotchWhoEngine",
                .product(name: "NotchWhoContract", package: "NotchakoExtensionKit"),
            ],
            path: "Tests/NotchWhoEngineTests"
        ),
        .testTarget(
            name: "NotchWhoServiceTests",
            dependencies: [
                "NotchWhoService",
                "NotchWhoEngine",
                .product(name: "NotchakoExtensionKit", package: "NotchakoExtensionKit"),
                .product(name: "NotchakoExtensionRuntime", package: "NotchakoExtensionKit"),
                .product(name: "NotchWhoContract", package: "NotchakoExtensionKit"),
            ],
            path: "Tests/NotchWhoServiceTests"
        ),
    ],
    swiftLanguageModes: [.v5]
)
