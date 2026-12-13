// swift-tools-version: 6.0
import PackageDescription

// Swift Package Manager only reads a manifest at the root of a repository it
// fetches by URL. This manifest lets a pinned, remote build (for example
// Notchako's release build) use the SDK straight from this repository. It
// points at the sources in Packages/NotchakoExtensionKit and copies nothing.
//
// Local development uses Packages/NotchakoExtensionKit/Package.swift directly.
// Keep the two target lists the same; Distribution/test_layout.py checks it.
let sources = "Packages/NotchakoExtensionKit/Sources"

let package = Package(
    name: "Notchako-Extensions",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "NotchakoExtensionKit", targets: ["NotchakoExtensionKit"]),
        .library(name: "NotchakoExtensionRuntime", targets: ["NotchakoExtensionRuntime"]),
        .library(name: "NotchWhoContract", targets: ["NotchWhoContract"]),
        .library(name: "BrowserLiveAudioContract", targets: ["BrowserLiveAudioContract"]),
    ],
    targets: [
        .target(name: "NotchakoExtensionKit", path: "\(sources)/NotchakoExtensionKit"),
        .target(name: "NotchakoExtensionRuntime", dependencies: ["NotchakoExtensionKit"],
                path: "\(sources)/NotchakoExtensionRuntime"),
        .target(name: "NotchWhoContract", dependencies: ["NotchakoExtensionKit"],
                path: "\(sources)/NotchWhoContract"),
        .target(name: "BrowserLiveAudioContract", dependencies: ["NotchakoExtensionKit"],
                path: "\(sources)/BrowserLiveAudioContract"),
    ],
    swiftLanguageModes: [.v6]
)
