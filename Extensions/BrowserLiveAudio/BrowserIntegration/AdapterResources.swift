import Foundation

/// Where the vendored MediaRemote adapter lives: a perl script and the
/// framework it loads. Both run inside Apple's own /usr/bin/perl.
public struct AdapterResources: Equatable, Sendable {
    public static let scriptName = "mediaremote-adapter.pl"
    public static let frameworkName = "MediaRemoteAdapter.framework"
    public static let perl = URL(fileURLWithPath: "/usr/bin/perl")

    public var script: URL
    public var framework: URL

    public init(script: URL, framework: URL) {
        self.script = script
        self.framework = framework
    }

    /// Finds the adapter inside the app (Contents/Resources and
    /// Contents/Frameworks). Debug builds also look in the project folder:
    /// Vendor/mediaremote-adapter/bin for the script and build/ for the
    /// framework built by Scripts/build-adapter.sh. Release builds never run
    /// an adapter from outside the signed app.
    public static func locate(bundle: Bundle = .main,
                              fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) })
        -> AdapterResources? {
        candidates(resourceURL: bundle.resourceURL, frameworksURL: bundle.privateFrameworksURL,
                   executableURL: bundle.executableURL?.resolvingSymlinksInPath())
            .first { fileExists($0.script.path) && fileExists($0.framework.path) }
    }

    /// Every place looked at, in order.
    static func candidates(resourceURL: URL?, frameworksURL: URL?, executableURL: URL?) -> [AdapterResources] {
        var candidates: [AdapterResources] = []
        if let resourceURL, let frameworksURL {
            candidates.append(AdapterResources(script: resourceURL.appendingPathComponent(scriptName),
                                               framework: frameworksURL.appendingPathComponent(frameworkName)))
        }
        #if DEBUG
        var dir = executableURL?.deletingLastPathComponent()
        for _ in 0..<6 {
            guard let d = dir else { break }
            candidates.append(AdapterResources(
                script: d.appendingPathComponent("Vendor/mediaremote-adapter/bin/\(scriptName)"),
                framework: d.appendingPathComponent("build/\(frameworkName)")))
            dir = d.deletingLastPathComponent()
        }
        #endif
        return candidates
    }
}
