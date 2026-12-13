import Foundation
import NotchakoExtensionKit

// What Browser Live Audio and Notchako say to each other.
//
// Audio never crosses this boundary: the companion analyses sound in memory and
// sends a handful of band levels. No message here can carry audio samples.

/// Browser Live Audio's entry in the host's allow-list. Shared so both sides agree on it.
public enum BrowserLiveAudioExtension {
    public static let identifier: ExtensionIdentifier = "dev.fnsh.notchako.audio"

    public static let descriptor = ExtensionDescriptor(
        id: identifier,
        bundleIdentifier: "dev.fnsh.notchako.audio",
        displayName: "Browser Live Audio",
        summary: "Music from any app, browsers included, with bars that follow the beat.",
        socketName: "la",
        urlScheme: "notchako-liveaudio",
        capabilities: [.audioVisualization, .nowPlaying, .notchActivity],
        permissions: [.systemAudioCapture],
        supportedAPIVersions: 1...1,
        minimumVersion: ExtensionVersion(1, 0, 0),
        isExperimental: false,
        symbolName: "waveform"
    )
}

// MARK: - Visualization

/// Host → companion: start or stop sending levels. Capture runs only while
/// `enabled` is true; turning it off releases the audio tap at once.
public struct AudioCaptureCommand: ExtensionPayload, Equatable {
    public static let topic = "audio.capture"
    public static let bandCounts = 1...16
    public static let rates = 1...60

    public var enabled: Bool
    /// How many frequency bands to report, lowest first.
    public var bandCount: Int
    /// Upper bound on level events per second; newer levels replace unsent ones.
    public var maximumRate: Int

    public init(enabled: Bool, bandCount: Int = 4, maximumRate: Int = 60) {
        self.enabled = enabled
        self.bandCount = bandCount
        self.maximumRate = maximumRate
    }

    public func validate() throws {
        guard Self.bandCounts.contains(bandCount), Self.rates.contains(maximumRate) else {
            throw ExtensionError.schema(topic: Self.topic, reason: "bandCount or maximumRate is out of range.")
        }
    }
}

/// Companion → host: the current band levels. A few bytes, sent at most
/// `AudioCaptureCommand.maximumRate` times a second.
public struct AudioLevelsEvent: ExtensionPayload, Equatable {
    public static let topic = "audio.levels"

    /// 0…255 per band, lowest frequency first.
    public var bands: [UInt8]
    /// False when capture is running but nothing audible played for about a second.
    public var signal: Bool

    public init(bands: [UInt8], signal: Bool) {
        self.bands = bands
        self.signal = signal
    }

    /// Quantises 0…1 levels. Values outside the range (and NaN) are clamped.
    public init(levels: [Float], signal: Bool) {
        bands = levels.map { level in
            guard level.isFinite else { return 0 }
            return UInt8((min(max(level, 0), 1) * 255).rounded())
        }
        self.signal = signal
    }

    /// The levels as 0…1 values.
    public var levels: [Float] { bands.map { Float($0) / 255 } }

    public func validate() throws {
        guard AudioCaptureCommand.bandCounts.contains(bands.count) else {
            throw ExtensionError.schema(topic: Self.topic, reason: "bands must hold 1 to 16 values.")
        }
    }
}

// MARK: - Now playing

/// Host → companion: start or stop following what is playing.
public struct NowPlayingSubscription: ExtensionPayload, Equatable {
    public static let topic = "audio.nowPlaying.subscribe"
    public var enabled: Bool
    public init(enabled: Bool) { self.enabled = enabled }
}

/// What is playing, as macOS reports it for any app.
public struct NowPlayingSnapshot: Codable, Equatable, Sendable {
    public static let maximumTextCharacters = 512

    public var title: String
    public var artist: String
    public var album: String
    /// The process that plays the audio.
    public var bundleIdentifier: String
    /// The app the user sees (for example Safari), even when a helper plays the audio.
    public var applicationBundleIdentifier: String
    public var playing: Bool
    public var rate: Double
    public var duration: Double?
    public var elapsed: Double?
    /// When `elapsed` was measured.
    public var timestamp: Date?
    public var shuffleMode: Int?
    public var repeatMode: Int?
    /// MediaRemote command numbers the app currently accepts.
    public var supportedCommands: [Int]

    public init(title: String, artist: String, album: String, bundleIdentifier: String,
                applicationBundleIdentifier: String, playing: Bool, rate: Double, duration: Double?,
                elapsed: Double?, timestamp: Date?, shuffleMode: Int?, repeatMode: Int?, supportedCommands: [Int]) {
        self.title = title
        self.artist = artist
        self.album = album
        self.bundleIdentifier = bundleIdentifier
        self.applicationBundleIdentifier = applicationBundleIdentifier
        self.playing = playing
        self.rate = rate
        self.duration = duration
        self.elapsed = elapsed
        self.timestamp = timestamp
        self.shuffleMode = shuffleMode
        self.repeatMode = repeatMode
        self.supportedCommands = supportedCommands
    }

    /// Shortens over-long text so a sender never produces an invalid snapshot.
    public static func clipped(_ text: String) -> String {
        text.count <= maximumTextCharacters ? text : String(text.prefix(maximumTextCharacters))
    }

    fileprivate var isValid: Bool {
        func text(_ value: String) -> Bool { value.count <= Self.maximumTextCharacters }
        func seconds(_ value: Double?) -> Bool { value.map { $0.isFinite && $0 >= 0 && $0 < 31_536_000 } ?? true }
        return !title.isEmpty && text(title) && text(artist) && text(album)
            && (1...255).contains(bundleIdentifier.utf8.count)
            && (1...255).contains(applicationBundleIdentifier.utf8.count)
            && rate.isFinite && abs(rate) <= 64
            && seconds(duration) && seconds(elapsed)
            && supportedCommands.count <= 64
    }
}

/// Companion → host: the current track, or `info == nil` when nothing plays.
public struct NowPlayingEvent: ExtensionPayload, Equatable {
    public static let topic = "audio.nowPlaying"

    public var info: NowPlayingSnapshot?
    /// Changes whenever the artwork changes. The image follows in a `NowPlayingArtworkEvent`.
    public var artworkID: String?

    public init(info: NowPlayingSnapshot?, artworkID: String? = nil) {
        self.info = info
        self.artworkID = artworkID
    }

    public func validate() throws {
        if let info, !info.isValid {
            throw ExtensionError.schema(topic: Self.topic, reason: "info is not valid.")
        }
        if let artworkID, !NowPlayingArtworkEvent.isIdentifier(artworkID) {
            throw ExtensionError.schema(topic: Self.topic, reason: "artworkID is not valid.")
        }
    }
}

/// Companion → host: album artwork, already scaled down by the companion.
public struct NowPlayingArtworkEvent: ExtensionPayload, Equatable {
    public static let topic = "audio.artwork"
    /// Encoded image bytes (JPEG or PNG). Fits one frame after base64 expansion.
    public static let maximumBytes = 160_000

    public var artworkID: String
    public var data: Data

    public init(artworkID: String, data: Data) {
        self.artworkID = artworkID
        self.data = data
    }

    static func isIdentifier(_ text: String) -> Bool {
        (1...64).contains(text.utf8.count) && text.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A) || byte == 0x2D
        }
    }

    public func validate() throws {
        guard Self.isIdentifier(artworkID) else {
            throw ExtensionError.schema(topic: Self.topic, reason: "artworkID is not valid.")
        }
        guard !data.isEmpty, data.count <= Self.maximumBytes else {
            throw ExtensionError.schema(topic: Self.topic, reason: "The artwork is empty or too large.")
        }
    }
}

/// Host → companion: a playback control the user pressed in the notch.
public struct PlaybackCommand: ExtensionPayload, Equatable {
    public static let topic = "audio.playback"

    public enum Action: String, Codable, Sendable, CaseIterable {
        case togglePlayPause, next, previous, seek, shuffle, repeatMode
    }

    public var action: Action
    /// Seconds, for `seek`.
    public var position: Double?
    /// For `shuffle`.
    public var enabled: Bool?
    /// For `repeatMode`: 1 = off, 2 = one song, 3 = whole playlist.
    public var mode: Int?

    public init(action: Action, position: Double? = nil, enabled: Bool? = nil, mode: Int? = nil) {
        self.action = action
        self.position = position
        self.enabled = enabled
        self.mode = mode
    }

    public func validate() throws {
        switch action {
        case .seek:
            guard let position, position.isFinite, position >= 0, position < 31_536_000 else {
                throw ExtensionError.schema(topic: Self.topic, reason: "seek needs a position.")
            }
        case .shuffle:
            guard enabled != nil else { throw ExtensionError.schema(topic: Self.topic, reason: "shuffle needs enabled.") }
        case .repeatMode:
            guard let mode, (1...3).contains(mode) else {
                throw ExtensionError.schema(topic: Self.topic, reason: "repeatMode needs a mode from 1 to 3.")
            }
        case .togglePlayPause, .next, .previous:
            break
        }
    }
}
