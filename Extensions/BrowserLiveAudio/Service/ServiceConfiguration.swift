import BrowserLiveAudioEngine
import Foundation
import NotchakoExtensionKit
import NotchakoExtensionRuntime

/// Where the service finds its manifest and socket, whom it trusts, and its timings.
public struct LiveAudioServiceConfiguration {
    public var loadManifest: () throws -> ExtensionManifest
    public var socketDirectory: () throws -> URL
    public var validator: ExtensionSecurityValidator
    public var connectionOptions: ExtensionConnectionOptions
    /// Architecture section 9: quit this long after the last reason to run.
    public var idleQuitDelay: TimeInterval
    /// The visualization activity asks for this lifetime and is renewed before it ends.
    public var activityTimeToLive: TimeInterval
    public var activityRenewalInterval: TimeInterval

    #if DEBUG
    /// Debug builds only: made-up sound and a made-up track instead of the
    /// tap and the adapter. Nothing is captured, so there is no consent step
    /// and no capture indicator.
    public var isSynthetic = false
    #else
    var isSynthetic: Bool { false }
    #endif

    public init(loadManifest: @escaping () throws -> ExtensionManifest,
                socketDirectory: @escaping () throws -> URL,
                validator: ExtensionSecurityValidator,
                connectionOptions: ExtensionConnectionOptions = ExtensionConnectionOptions(),
                idleQuitDelay: TimeInterval = 20,
                activityTimeToLive: TimeInterval = 30,
                activityRenewalInterval: TimeInterval = 20) {
        self.loadManifest = loadManifest
        self.socketDirectory = socketDirectory
        self.validator = validator
        self.connectionOptions = connectionOptions
        self.idleQuitDelay = idleQuitDelay
        self.activityTimeToLive = activityTimeToLive
        self.activityRenewalInterval = activityRenewalInterval
    }
}

/// The parts that touch hardware, processes, preferences and time.
public struct LiveAudioServiceDependencies {
    public var levelMonitor: LevelMonitoring
    public var nowPlayingMonitor: NowPlayingMonitoring
    public var power: PowerConditions
    public var preferences: PreferenceStore
    public var clock: ServiceClock

    public init(levelMonitor: LevelMonitoring, nowPlayingMonitor: NowPlayingMonitoring, power: PowerConditions,
                preferences: PreferenceStore, clock: ServiceClock) {
        self.levelMonitor = levelMonitor
        self.nowPlayingMonitor = nowPlayingMonitor
        self.power = power
        self.preferences = preferences
        self.clock = clock
    }
}

extension LiveAudioService {
    /// The service as the app runs it. Creating it starts nothing: no tap, no
    /// adapter process and no socket until `start()`.
    public static func standard(environment: [String: String] = ProcessInfo.processInfo.environment) -> LiveAudioService {
        let validator = standardValidator()
        var configuration = LiveAudioServiceConfiguration(
            loadManifest: { try bundledManifest(environment: environment) },
            socketDirectory: { try ExtensionSocketDirectory.resolve(teamIdentifier: validator.ownTeamIdentifier) },
            validator: validator)
        var dependencies = LiveAudioServiceDependencies(
            levelMonitor: AudioLevelMonitor(), nowPlayingMonitor: NowPlayingMonitor(),
            power: SystemPowerConditions(), preferences: UserDefaultsPreferenceStore(), clock: MainQueueClock())
        #if DEBUG
        if environment["BROWSERLIVEAUDIO_SYNTHETIC"] == "1" {
            configuration.isSynthetic = true
            dependencies.levelMonitor = AudioLevelMonitor(hardware: SyntheticAudioHardware())
            dependencies.nowPlayingMonitor = SyntheticNowPlayingMonitor()
        }
        #endif
        return LiveAudioService(configuration: configuration, dependencies: dependencies)
    }

    /// `Contents/Resources/manifest.json` of the running app. Debug builds can
    /// point `BROWSERLIVEAUDIO_MANIFEST` at a file, to run the bare executable.
    public nonisolated static func bundledManifest(environment: [String: String] = ProcessInfo.processInfo.environment,
                                       bundle: Bundle = .main) throws -> ExtensionManifest {
        #if DEBUG
        if let path = environment["BROWSERLIVEAUDIO_MANIFEST"], !path.isEmpty {
            let url = URL(fileURLWithPath: path)
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size <= ExtensionManifest.maximumFileBytes else {
                throw ExtensionError.invalidManifest("The manifest is larger than \(ExtensionManifest.maximumFileBytes) bytes.")
            }
            return try ExtensionManifest.decode(Data(contentsOf: url))
        }
        #endif
        return try ExtensionDiscovery.readManifest(inBundleAt: bundle.bundleURL)
    }

    /// Release builds trust only Notchako signed by the same team. A debug
    /// build without a team signature accepts unsigned Notchako debug builds
    /// of the same user instead (architecture section 11).
    nonisolated static func standardValidator() -> ExtensionSecurityValidator {
        let validator = ExtensionSecurityValidator()
        #if DEBUG
        if validator.ownTeamIdentifier == nil {
            return ExtensionSecurityValidator(policy: .development())
        }
        #endif
        return validator
    }
}
