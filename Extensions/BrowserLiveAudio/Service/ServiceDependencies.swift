import BrowserLiveAudioContract
import BrowserLiveAudioEngine
import Foundation

// The pieces the service is built from, each behind a small protocol so tests
// can stand in for the audio tap, the adapter process, the power state and time.

// MARK: - Engine

/// The audio tap and its analysis (`AudioLevelMonitor`).
public protocol LevelMonitoring: AnyObject {
    var onLevels: (@Sendable (AudioLevels) -> Void)? { get set }
    var onStateChange: (@Sendable (AudioLevelMonitor.State) -> Void)? { get set }
    var state: AudioLevelMonitor.State { get }
    /// Starts capture, or changes the band count and rate while it runs.
    func start(bandCount: Int, maximumRate: Int)
    /// Releases the tap before returning.
    func stop()
}

extension AudioLevelMonitor: LevelMonitoring {}

/// What plays in any app, through the MediaRemote adapter (`NowPlayingMonitor`).
public protocol NowPlayingMonitoring: AnyObject {
    var isAvailable: Bool { get }
    /// `problem` hears when the adapter could not be started (a failed
    /// signature check of the app, or a process that did not start).
    func start(_ update: @escaping @Sendable (NowPlayingUpdate) -> Void,
               problem: @escaping @Sendable (NowPlayingProblem) -> Void)
    /// Ends the adapter process.
    func stop()
    func send(_ command: PlaybackCommand)
}

extension NowPlayingMonitor: NowPlayingMonitoring {}

// MARK: - Power

/// Low Power Mode and the thermal state, as macOS reports them.
public protocol PowerConditions: AnyObject {
    var isLowPowerModeEnabled: Bool { get }
    var thermalState: ProcessInfo.ThermalState { get }
    /// Called on the main queue whenever either value may have changed.
    var onChange: (@MainActor () -> Void)? { get set }
}

/// The real values, from `ProcessInfo` and its notifications.
public final class SystemPowerConditions: PowerConditions {
    public var onChange: (@MainActor () -> Void)?
    private var observers: [NSObjectProtocol] = []

    public init() {
        let center = NotificationCenter.default
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onChange?() }
            })
        }
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    public var isLowPowerModeEnabled: Bool { ProcessInfo.processInfo.isLowPowerModeEnabled }
    public var thermalState: ProcessInfo.ThermalState { ProcessInfo.processInfo.thermalState }
}

// MARK: - Time

/// Something scheduled that has not run yet.
public protocol ScheduledWork: AnyObject {
    func cancel()
}

/// Monotonic time and one-off timers on the main actor, injected so tests
/// never wait for real.
@MainActor
public protocol ServiceClock: AnyObject {
    /// Seconds since an arbitrary fixed point. Never goes backwards.
    var now: TimeInterval { get }
    /// Runs `work` on the main actor after `seconds`, unless cancelled first.
    func schedule(after seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> ScheduledWork
}

/// The real clock: system uptime and the main dispatch queue.
@MainActor
public final class MainQueueClock: ServiceClock {
    public init() {}

    public var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    public func schedule(after seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> ScheduledWork {
        let item = DispatchWorkItem { MainActor.assumeIsolated { work() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, seconds), execute: item)
        return DispatchedWork(item: item)
    }

    private final class DispatchedWork: ScheduledWork {
        let item: DispatchWorkItem
        init(item: DispatchWorkItem) { self.item = item }
        func cancel() { item.cancel() }
    }
}

// MARK: - Preferences

/// Where the companion keeps its own few settings. Its own preferences
/// domain only; it never reads what Notchako stored.
public protocol PreferenceStore: AnyObject {
    func bool(forKey key: String) -> Bool?
    func set(_ value: Bool?, forKey key: String)
}

/// `UserDefaults.standard`, which for the app is its own domain
/// (`dev.fnsh.notchako.audio`).
public final class UserDefaultsPreferenceStore: PreferenceStore {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func bool(forKey key: String) -> Bool? {
        defaults.object(forKey: key) == nil ? nil : defaults.bool(forKey: key)
    }

    public func set(_ value: Bool?, forKey key: String) {
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
}

/// Kept in memory only. Tests use it, so they never write preferences.
public final class InMemoryPreferenceStore: PreferenceStore {
    private var values: [String: Bool]

    public init(_ values: [String: Bool] = [:]) {
        self.values = values
    }

    public func bool(forKey key: String) -> Bool? { values[key] }
    public func set(_ value: Bool?, forKey key: String) { values[key] = value }
}
