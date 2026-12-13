import Foundation

/// Where each frequency band starts and ends.
///
/// Four bands (bass, low-mids, mids, highs) use the edges Notchako has always
/// used. Other counts split the same range evenly on a log scale, which is how
/// we hear pitch, so each band covers a similar musical span.
public enum BandLayout {
    public static let bandCounts = 1...16
    public static let lowestFrequency: Float = 40
    public static let highestFrequency: Float = 9000
    /// Band edges in Hz for the classic four bars.
    public static let fourBandEdges: [Float] = [40, 160, 600, 2500, 9000]

    /// `bandCount + 1` edges in Hz, lowest first. Counts outside 1…16 are clamped.
    public static func edges(bandCount: Int) -> [Float] {
        let count = min(max(bandCount, bandCounts.lowerBound), bandCounts.upperBound)
        if count == 4 { return fourBandEdges }
        let ratio = highestFrequency / lowestFrequency
        return (0...count).map { index in
            if index == 0 { return lowestFrequency }
            if index == count { return highestFrequency }
            return lowestFrequency * pow(ratio, Float(index) / Float(count))
        }
    }
}
