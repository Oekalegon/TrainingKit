import Foundation

/// The power at a point in time during an ``Activity`` (IOS-128), in watts.
///
/// Running power comes from the Apple Watch, cycling power from a power meter. A stretch without
/// readings (a pause) has no samples; a reading of zero (coasting) is kept, as it counts towards the
/// average and the normalized power.
public struct PowerSample: Sendable, Codable, Hashable {
    /// How long a window the stored power is averaged over. Shorter than the other series, so the
    /// 30-second rolling average of ``PowerStats/normalizedWatts`` stays close to one from every reading.
    public static let windowSeconds: TimeInterval = 5

    /// When this power was recorded.
    public let time: Date
    /// The power in watts.
    public let watts: Double

    /// Creates a power sample.
    ///
    /// - Parameters:
    ///   - time: When this power was recorded.
    ///   - watts: The power in watts.
    public init(time: Date, watts: Double) {
        self.time = time
        self.watts = watts
    }

    /// A power series from individual readings, averaged over ``windowSeconds``-long windows.
    /// Readings that are negative or not finite are left out; zeros are kept.
    ///
    /// - Parameter readings: Times and watts, in any order.
    /// - Returns: One sample per window that has a reading, in time order.
    public static func averaged(_ readings: [(time: Date, value: Double)]) -> [PowerSample] {
        WindowAverage.average(readings.filter { $0.value.isFinite && $0.value >= 0 }, everySeconds: windowSeconds)
            .map { PowerSample(time: $0.time, watts: $0.value) }
    }
}
