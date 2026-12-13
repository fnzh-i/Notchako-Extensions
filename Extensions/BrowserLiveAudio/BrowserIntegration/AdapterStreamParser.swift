import Foundation

/// Splits the adapter's output into JSON lines and keeps the merged state.
/// Not thread-safe: use it from one queue.
final class AdapterStreamParser {
    struct Update {
        var info: NowPlayingInfo?
        /// True when the artwork changed since the last update.
        var artworkChanged: Bool
        /// The new artwork's bytes; nil when it changed to none.
        var artworkData: Data?
    }

    /// A line longer than this is dropped rather than buffered without end.
    /// Artwork arrives base64-encoded on one line, so this is generous.
    static let maximumLineBytes = 32 * 1024 * 1024

    private var buffer = Data()
    private var state: [String: Any] = [:]
    private var lastArtwork: String?
    private var skippingLine = false

    func reset() {
        buffer.removeAll()
        state.removeAll()
        lastArtwork = nil
        skippingLine = false
    }

    /// Feeds raw output; returns one update per valid line.
    func feed(_ data: Data) -> [Update] {
        var updates: [Update] = []
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            if skippingLine {
                skippingLine = false
                continue
            }
            guard NowPlayingParser.merge(&state, line: Data(line)) else { continue }
            let info = NowPlayingParser.info(from: state)
            // Only decode artwork when it actually changed.
            let encoded = state["artworkData"] as? String
            var update = Update(info: info, artworkChanged: false, artworkData: nil)
            if encoded != lastArtwork {
                lastArtwork = encoded
                update.artworkChanged = true
                update.artworkData = encoded.flatMap { Data(base64Encoded: $0) }
            }
            updates.append(update)
        }
        if buffer.count > Self.maximumLineBytes {
            buffer.removeAll()
            skippingLine = true
        }
        return updates
    }
}
