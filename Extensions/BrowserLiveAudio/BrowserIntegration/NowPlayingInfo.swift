import BrowserLiveAudioContract
import Foundation

/// What's playing right now, in any app (Spotify, Music, browsers…).
public struct NowPlayingInfo: Equatable, Sendable {
    public var title: String
    public var artist: String
    public var album: String
    public var bundleID: String
    /// The real app (e.g. Safari), even when audio plays through a helper process.
    public var appBundleID: String
    public var playing: Bool
    public var rate: Double
    public var duration: Double?
    public var elapsed: Double?
    public var timestamp: Date?
    public var shuffleMode: Int?
    public var repeatMode: Int?
    public var supportedCommands: Set<Int>

    public init(title: String, artist: String, album: String, bundleID: String, appBundleID: String,
                playing: Bool, rate: Double, duration: Double?, elapsed: Double?, timestamp: Date?,
                shuffleMode: Int?, repeatMode: Int?, supportedCommands: Set<Int>) {
        self.title = title
        self.artist = artist
        self.album = album
        self.bundleID = bundleID
        self.appBundleID = appBundleID
        self.playing = playing
        self.rate = rate
        self.duration = duration
        self.elapsed = elapsed
        self.timestamp = timestamp
        self.shuffleMode = shuffleMode
        self.repeatMode = repeatMode
        self.supportedCommands = supportedCommands
    }

    /// Current position, estimated from the last report so it can tick smoothly.
    public func elapsed(at now: Date) -> Double? {
        guard let elapsed else { return nil }
        var value = elapsed
        if playing, let timestamp { value += now.timeIntervalSince(timestamp) * rate }
        if let duration { value = min(value, duration) }
        return max(value, 0)
    }

    public var shuffleOn: Bool { (shuffleMode ?? 1) != 1 }
    public var canShuffle: Bool { shuffleMode != nil || supportedCommands.contains(6) }
    public var canRepeat: Bool { repeatMode != nil || supportedCommands.contains(7) }

    /// The app the user sees, and whether it is a web browser.
    public var application: PlayingApplication { PlayingApplication(bundleIdentifier: appBundleID) }

    /// The message form. Text is clipped and numbers are kept in the ranges
    /// the contract accepts, so the result always validates.
    public var snapshot: NowPlayingSnapshot {
        func seconds(_ value: Double?) -> Double? {
            guard let value, value.isFinite, value >= 0, value < 31_536_000 else { return nil }
            return value
        }
        let safeRate = rate.isFinite ? min(max(rate, -64), 64) : 1
        return NowPlayingSnapshot(
            title: NowPlayingSnapshot.clipped(title),
            artist: NowPlayingSnapshot.clipped(artist),
            album: NowPlayingSnapshot.clipped(album),
            bundleIdentifier: Self.identifier(bundleID),
            applicationBundleIdentifier: Self.identifier(appBundleID),
            playing: playing,
            rate: safeRate,
            duration: seconds(duration),
            elapsed: seconds(elapsed),
            timestamp: timestamp,
            shuffleMode: shuffleMode,
            repeatMode: repeatMode,
            supportedCommands: Array(supportedCommands.sorted().prefix(64))
        )
    }

    /// Bundle identifiers are 1…255 bytes in the contract.
    private static func identifier(_ text: String) -> String {
        guard !text.isEmpty else { return "unknown" }
        guard text.utf8.count > 255 else { return text }
        var result = ""
        for character in text {
            if result.utf8.count + String(character).utf8.count > 255 { break }
            result.append(character)
        }
        return result
    }
}

/// Pure parsing of the adapter's JSON lines.
public enum NowPlayingParser {
    /// Merges one stream line into `state`. Returns false if the line isn't valid.
    public static func merge(_ state: inout [String: Any], line: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let payload = object["payload"] as? [String: Any]
        else { return false }
        if (object["diff"] as? Bool) == true {
            for (key, value) in payload {
                if value is NSNull { state.removeValue(forKey: key) } else { state[key] = value }
            }
        } else {
            state = payload.filter { !($0.value is NSNull) }
        }
        return true
    }

    public static func info(from s: [String: Any]) -> NowPlayingInfo? {
        guard let title = s["title"] as? String, !title.isEmpty,
              let bundle = s["bundleIdentifier"] as? String
        else { return nil }
        func seconds(_ key: String) -> Double? { (s[key] as? NSNumber).map { $0.doubleValue / 1_000_000 } }
        let commands = (s["supportedCommands"] as? [[String: Any]] ?? [])
            .filter { ($0["enabled"] as? Bool) ?? true }
            .compactMap { ($0["id"] as? NSNumber)?.intValue }
        return NowPlayingInfo(
            title: title,
            artist: s["artist"] as? String ?? "",
            album: s["album"] as? String ?? "",
            bundleID: bundle,
            appBundleID: s["parentApplicationBundleIdentifier"] as? String ?? bundle,
            playing: s["playing"] as? Bool ?? false,
            rate: (s["playbackRate"] as? NSNumber)?.doubleValue ?? 1,
            duration: seconds("durationMicros").flatMap { $0 > 0 ? $0 : nil },
            elapsed: seconds("elapsedTimeMicros"),
            timestamp: seconds("timestampEpochMicros").map { Date(timeIntervalSince1970: $0) },
            shuffleMode: (s["shuffleMode"] as? NSNumber)?.intValue,
            repeatMode: (s["repeatMode"] as? NSNumber)?.intValue,
            supportedCommands: Set(commands)
        )
    }

    /// Repeat cycles off → playlist → one song → off, like Apple Music.
    public static func nextRepeatMode(after mode: Int?) -> Int {
        switch mode ?? 1 {
        case 1: 3
        case 3: 2
        default: 1
        }
    }

    /// Spotify only knows repeat on/off, so it toggles between off and playlist.
    public static func nextRepeatMode(for info: NowPlayingInfo) -> Int {
        if info.bundleID == "com.spotify.client" { return (info.repeatMode ?? 1) == 1 ? 3 : 1 }
        return nextRepeatMode(after: info.repeatMode)
    }
}
