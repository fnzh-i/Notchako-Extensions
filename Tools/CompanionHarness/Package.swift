// swift-tools-version: 6.0
import PackageDescription

// Headless stand-ins for the two companion apps, for end-to-end checks with a
// real Notchako backend. Each one runs the companion's real service (the same
// code the app runs) with fake hardware: a scripted NotchWho engine and camera,
// and made-up sound and track for Browser Live Audio. No window, no menu bar
// item, no camera, no audio tap, no adapter process.
//
// Debug builds only: the harnesses trust unsigned peers (architecture section
// 11) and refuse to start in a release build.
//
//   HarnessSupport        arguments, event lines, signals, the misbehaving peer
//   NotchWhoHarness       the scripted engine and camera, and the NotchWho run
//   LiveAudioHarness      the Browser Live Audio run
//   notchwho-harness      executable
//   liveaudio-harness     executable
let package = Package(
    name: "CompanionHarness",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "notchwho-harness", targets: ["notchwho-harness"]),
        .executable(name: "liveaudio-harness", targets: ["liveaudio-harness"]),
    ],
    dependencies: [
        .package(path: "../../Packages/NotchakoExtensionKit"),
        .package(path: "../../Extensions/NotchWho"),
        .package(path: "../../Extensions/BrowserLiveAudio"),
    ],
    targets: [
        .target(
            name: "HarnessSupport",
            dependencies: [
                .product(name: "NotchakoExtensionKit", package: "NotchakoExtensionKit"),
                .product(name: "NotchakoExtensionRuntime", package: "NotchakoExtensionKit"),
            ]
        ),
        .target(
            name: "NotchWhoHarness",
            dependencies: [
                "HarnessSupport",
                .product(name: "NotchWhoService", package: "NotchWho"),
                .product(name: "NotchWhoEngine", package: "NotchWho"),
                .product(name: "NotchWhoContract", package: "NotchakoExtensionKit"),
                .product(name: "NotchakoExtensionKit", package: "NotchakoExtensionKit"),
                .product(name: "NotchakoExtensionRuntime", package: "NotchakoExtensionKit"),
            ]
        ),
        .target(
            name: "LiveAudioHarness",
            dependencies: [
                "HarnessSupport",
                .product(name: "BrowserLiveAudioService", package: "BrowserLiveAudio"),
                .product(name: "BrowserLiveAudioEngine", package: "BrowserLiveAudio"),
                .product(name: "BrowserLiveAudioContract", package: "NotchakoExtensionKit"),
                .product(name: "NotchakoExtensionKit", package: "NotchakoExtensionKit"),
                .product(name: "NotchakoExtensionRuntime", package: "NotchakoExtensionKit"),
            ]
        ),
        .executableTarget(name: "notchwho-harness", dependencies: ["NotchWhoHarness", "HarnessSupport"]),
        .executableTarget(name: "liveaudio-harness", dependencies: ["LiveAudioHarness", "HarnessSupport"]),
        .testTarget(
            name: "CompanionHarnessTests",
            dependencies: [
                "HarnessSupport", "NotchWhoHarness", "LiveAudioHarness",
                .product(name: "NotchWhoService", package: "NotchWho"),
                .product(name: "NotchWhoContract", package: "NotchakoExtensionKit"),
                .product(name: "NotchakoExtensionKit", package: "NotchakoExtensionKit"),
                .product(name: "NotchakoExtensionRuntime", package: "NotchakoExtensionKit"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
