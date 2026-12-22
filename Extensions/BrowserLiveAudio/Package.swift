// swift-tools-version: 6.0
import PackageDescription

// Browser Live Audio: music from any app, browsers included, with bars that
// follow the beat. It runs as its own companion app next to Notchako.
//
// Three layers, one target each:
// - BrowserLiveAudioEngine: the audio tap, the analysis and the now-playing adapter.
// - BrowserLiveAudioService: the connection to Notchako and the rules around it
//   (consent, power, quitting). No windows, so it is tested without any.
// - BrowserLiveAudio: the app itself (AppKit and SwiftUI).
//
// The sources sit in folders at the top of this package, so each target lists
// its own folders and excludes every other top-level item, or the build warns
// about unhandled files. Add new top-level items to `topLevel`.
let topLevel = [
    "App", "BrowserIntegration", "Capture", "Processing", "Service",
    "Resources", "Scripts", "Tests", "Vendor",
    "manifest.json", "README.md", "THIRD_PARTY_NOTICES.md", "known-limitations.md",
]

func everythingBut(_ sources: [String]) -> [String] {
    topLevel.filter { !sources.contains($0) }
}

let engineSources = ["Capture", "Processing", "BrowserIntegration"]

let package = Package(
    name: "BrowserLiveAudio",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "BrowserLiveAudioEngine", targets: ["BrowserLiveAudioEngine"]),
        .library(name: "BrowserLiveAudioService", targets: ["BrowserLiveAudioService"]),
        .executable(name: "BrowserLiveAudio", targets: ["BrowserLiveAudio"]),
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
            exclude: everythingBut(engineSources),
            sources: engineSources
        ),
        .target(
            name: "BrowserLiveAudioService",
            dependencies: [
                "BrowserLiveAudioEngine",
                .product(name: "NotchakoExtensionKit", package: "NotchakoExtensionKit"),
                .product(name: "NotchakoExtensionRuntime", package: "NotchakoExtensionKit"),
                .product(name: "BrowserLiveAudioContract", package: "NotchakoExtensionKit"),
            ],
            path: ".",
            exclude: everythingBut(["Service"]),
            sources: ["Service"]
        ),
        .executableTarget(
            name: "BrowserLiveAudio",
            dependencies: [
                "BrowserLiveAudioService",
                "BrowserLiveAudioEngine",
                .product(name: "NotchakoExtensionRuntime", package: "NotchakoExtensionKit"),
            ],
            path: ".",
            exclude: everythingBut(["App"]),
            sources: ["App"]
        ),
        .testTarget(
            name: "BrowserLiveAudioEngineTests",
            dependencies: [
                "BrowserLiveAudioEngine",
                .product(name: "BrowserLiveAudioContract", package: "NotchakoExtensionKit"),
            ],
            path: "Tests/BrowserLiveAudioEngineTests"
        ),
        .testTarget(
            name: "BrowserLiveAudioServiceTests",
            dependencies: [
                "BrowserLiveAudioService",
                "BrowserLiveAudioEngine",
                .product(name: "NotchakoExtensionKit", package: "NotchakoExtensionKit"),
                .product(name: "NotchakoExtensionRuntime", package: "NotchakoExtensionKit"),
                .product(name: "BrowserLiveAudioContract", package: "NotchakoExtensionKit"),
            ],
            path: "Tests/BrowserLiveAudioServiceTests"
        ),
    ],
    swiftLanguageModes: [.v5]
)
