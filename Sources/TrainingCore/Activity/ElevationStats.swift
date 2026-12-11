/// Summarized elevation for an ``Activity``: total ascent and descent and the lowest and highest
/// point. ``init(samples:thresholdMeters:)`` works them out from an elevation series.
public struct ElevationStats: Sendable, Codable, Hashable {
    /// Total climbed, in meters.
    public var gainMeters: Double
    /// Total descended, in meters.
    public var lossMeters: Double
    /// The lowest recorded elevation, in meters.
    public var minMeters: Double
    /// The highest recorded elevation, in meters.
    public var maxMeters: Double

    /// Creates an elevation summary.
    ///
    /// - Parameters:
    ///   - gainMeters: Total climbed, in meters.
    ///   - lossMeters: Total descended, in meters.
    ///   - minMeters: The lowest recorded elevation, in meters.
    ///   - maxMeters: The highest recorded elevation, in meters.
    public init(gainMeters: Double, lossMeters: Double, minMeters: Double, maxMeters: Double) {
        self.gainMeters = gainMeters
        self.lossMeters = lossMeters
        self.minMeters = minMeters
        self.maxMeters = maxMeters
    }
}
