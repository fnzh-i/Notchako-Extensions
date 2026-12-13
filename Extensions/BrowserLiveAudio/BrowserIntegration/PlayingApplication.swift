/// The app whose audio is playing, for display.
public struct PlayingApplication: Equatable, Sendable {
    public var bundleIdentifier: String
    /// A short name when the app is a known web browser.
    public var browserName: String?

    public var isBrowser: Bool { browserName != nil }

    public init(bundleIdentifier: String) {
        self.bundleIdentifier = bundleIdentifier
        browserName = KnownBrowsers.name(for: bundleIdentifier)
    }
}

/// Web browsers we recognise by bundle identifier. Only used to label what
/// plays; every app is followed the same way.
public enum KnownBrowsers {
    public static let names: [String: String] = [
        "com.apple.Safari": "Safari",
        "com.apple.SafariTechnologyPreview": "Safari Technology Preview",
        "com.google.Chrome": "Chrome",
        "com.google.Chrome.beta": "Chrome Beta",
        "com.google.Chrome.dev": "Chrome Dev",
        "com.google.Chrome.canary": "Chrome Canary",
        "org.chromium.Chromium": "Chromium",
        "org.mozilla.firefox": "Firefox",
        "org.mozilla.firefoxdeveloperedition": "Firefox Developer Edition",
        "org.mozilla.nightly": "Firefox Nightly",
        "com.microsoft.edgemac": "Edge",
        "com.microsoft.edgemac.Beta": "Edge Beta",
        "com.microsoft.edgemac.Dev": "Edge Dev",
        "com.microsoft.edgemac.Canary": "Edge Canary",
        "company.thebrowser.Browser": "Arc",
        "company.thebrowser.dia": "Dia",
        "com.brave.Browser": "Brave",
        "com.brave.Browser.beta": "Brave Beta",
        "com.brave.Browser.nightly": "Brave Nightly",
        "com.operasoftware.Opera": "Opera",
        "com.operasoftware.OperaGX": "Opera GX",
        "com.vivaldi.Vivaldi": "Vivaldi",
        "app.zen-browser.zen": "Zen",
        "com.kagi.kagimacOS": "Orion",
        "com.duckduckgo.macos.browser": "DuckDuckGo",
        "ru.yandex.desktop.yandex-browser": "Yandex Browser",
    ]

    public static func name(for bundleIdentifier: String) -> String? { names[bundleIdentifier] }

    public static func isBrowser(_ bundleIdentifier: String) -> Bool { names[bundleIdentifier] != nil }
}
