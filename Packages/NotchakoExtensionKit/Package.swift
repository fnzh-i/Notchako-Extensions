// swift-tools-version: 6.0
import PackageDescription

// NotchakoExtensionKit: the shared contract between Notchako and its companion
// extensions. It is compiled into the host and into each companion; it is never
// installed on its own.
//
//   NotchakoExtensionKit       value types and the wire format (Foundation only)
//   NotchakoExtensionRuntime   sockets, connections, discovery, registry, code-signing checks
//   NotchWhoContract           messages NotchWho and Notchako exchange
//   BrowserLiveAudioContract   messages Browser Live Audio and Notchako exchange
//
// Keep ../../Package.swift (the root manifest used for remote consumption) in
// step with the targets listed here.
let package = Package(
    name: "NotchakoExtensionKit",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "NotchakoExtensionKit", targets: ["NotchakoExtensionKit"]),
        .library(name: "NotchakoExtensionRuntime", targets: ["NotchakoExtensionRuntime"]),
        .library(name: "NotchWhoContract", targets: ["NotchWhoContract"]),
        .library(name: "BrowserLiveAudioContract", targets: ["BrowserLiveAudioContract"]),
    ],
    targets: [
        .target(name: "NotchakoExtensionKit"),
        .target(name: "NotchakoExtensionRuntime", dependencies: ["NotchakoExtensionKit"]),
        .target(name: "NotchWhoContract", dependencies: ["NotchakoExtensionKit"]),
        .target(name: "BrowserLiveAudioContract", dependencies: ["NotchakoExtensionKit"]),
        .executableTarget(name: "extensionkit-probe",
                          dependencies: ["NotchakoExtensionKit", "NotchakoExtensionRuntime", "NotchWhoContract", "BrowserLiveAudioContract"],
                          path: "Tools/extensionkit-probe"),
        .testTarget(name: "NotchakoExtensionKitTests",
                    dependencies: ["NotchakoExtensionKit", "NotchWhoContract", "BrowserLiveAudioContract"]),
        .testTarget(name: "NotchakoExtensionRuntimeTests",
                    dependencies: ["NotchakoExtensionRuntime", "NotchakoExtensionKit"]),
    ],
    swiftLanguageModes: [.v6]
)
