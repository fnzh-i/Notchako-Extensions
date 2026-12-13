import BrowserLiveAudioContract
import CoreGraphics
import Foundation
import ImageIO

/// Album artwork, ready to send: small enough for one message.
public struct NowPlayingArtwork: Equatable, Sendable {
    /// Derived from the original image bytes, so the same artwork always gets
    /// the same identifier.
    public var id: String
    /// JPEG, at most `NowPlayingArtworkEvent.maximumBytes`.
    public var data: Data

    public init(id: String, data: Data) {
        self.id = id
        self.data = data
    }

    public var event: NowPlayingArtworkEvent { NowPlayingArtworkEvent(artworkID: id, data: data) }
}

/// Scales artwork down and re-encodes it with ImageIO so it always fits.
public enum ArtworkEncoder {
    /// The notch shows artwork at a few dozen points; this leaves room for Retina.
    public static let maximumPixelSize = 300

    /// Sizes and JPEG qualities tried in order until the result fits.
    static let attempts: [(pixels: Int, quality: Double)] = [
        (300, 0.85), (300, 0.7), (240, 0.6), (180, 0.5), (128, 0.4), (96, 0.3), (64, 0.3),
    ]

    /// Artwork from the adapter's image bytes, or nil when they are not an image.
    public static func artwork(from data: Data, maximumBytes: Int = NowPlayingArtworkEvent.maximumBytes)
        -> NowPlayingArtwork? {
        encode(data, maximumBytes: maximumBytes).map { NowPlayingArtwork(id: identifier(for: data), data: $0) }
    }

    /// A JPEG of at most `maximumBytes`, or nil when `data` is not an image.
    public static func encode(_ data: Data, maximumBytes: Int = NowPlayingArtworkEvent.maximumBytes) -> Data? {
        guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0
        else { return nil }
        for attempt in attempts {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: attempt.pixels,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil)
            else { return nil }
            CGImageDestinationAddImage(destination, image,
                                       [kCGImageDestinationLossyCompressionQuality: attempt.quality] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return nil }
            if output.length > 0, output.length <= maximumBytes { return output as Data }
        }
        return nil
    }

    /// A short identifier from the bytes: their length and a 64-bit FNV-1a
    /// hash, in lowercase hex. Fits `NowPlayingArtworkEvent`'s identifier rules.
    public static func identifier(for data: Data) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in data {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(data.count, radix: 16) + "-" + String(hash, radix: 16)
    }
}
