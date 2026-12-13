import BrowserLiveAudioContract
import Foundation

/// One reading for the notch: a level per band and whether real sound arrived.
public struct AudioLevels: Equatable, Sendable {
    /// 0…1 per band, lowest frequency first.
    public var levels: [Float]
    /// False when nothing audible played for about a second.
    public var signal: Bool

    public init(levels: [Float], signal: Bool) {
        self.levels = levels
        self.signal = signal
    }

    /// The levels as sent to Notchako: one byte per band.
    public var bands: [UInt8] { event.bands }

    public var event: AudioLevelsEvent { AudioLevelsEvent(levels: levels, signal: signal) }
}

/// Keeps level updates under a rate limit without building a queue.
///
/// Only the newest reading is held. A reading that arrives too soon replaces
/// any earlier one that is still waiting, and is handed out when the interval
/// has passed. A reading that quantises to exactly what was last handed out is
/// dropped, so silence costs nothing. Pure value type; the caller owns the clock
/// and the timer.
public struct LevelThrottle: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        /// Hand this reading out now.
        case deliver(AudioLevels)
        /// Call `flush(at:)` after this many seconds.
        case flush(after: TimeInterval)
        /// Nothing to do.
        case none
    }

    public let interval: TimeInterval
    public private(set) var pending: AudioLevels?
    private var lastDelivery = -TimeInterval.infinity
    private var lastBands: AudioLevelsEvent?
    private var flushScheduled = false

    /// `maximumRate` is clamped to 1…60 per second.
    public init(maximumRate: Int) {
        let rate = min(max(maximumRate, AudioCaptureCommand.rates.lowerBound), AudioCaptureCommand.rates.upperBound)
        interval = 1 / Double(rate)
    }

    public mutating func offer(_ levels: AudioLevels, at now: TimeInterval) -> Action {
        if levels.event == lastBands {
            pending = nil
            return .none
        }
        if now - lastDelivery >= interval {
            pending = nil
            markDelivered(levels, at: now)
            return .deliver(levels)
        }
        pending = levels
        guard !flushScheduled else { return .none }
        flushScheduled = true
        return .flush(after: max(lastDelivery + interval - now, 0))
    }

    /// The waiting reading, if any, now that the interval has passed.
    public mutating func flush(at now: TimeInterval) -> AudioLevels? {
        flushScheduled = false
        guard let levels = pending else { return nil }
        pending = nil
        markDelivered(levels, at: now)
        return levels
    }

    private mutating func markDelivered(_ levels: AudioLevels, at now: TimeInterval) {
        lastDelivery = now
        lastBands = levels.event
    }
}
