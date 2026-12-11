import Foundation

/// One reading of a running-dynamics metric at a point in time during an ``Activity``.
///
/// What the value means, and in which unit, is set by the ``RunningDynamicsSeries`` field it sits in.
public struct RunningDynamicsSample: Sendable, Codable, Hashable {
    /// How long a window the stored readings are averaged over.
    public static let windowSeconds: TimeInterval = 10

    /// When this value was recorded.
    public let time: Date
    /// The value, in the unit of its series.
    public let value: Double

    /// Creates a sample.
    ///
    /// - Parameters:
    ///   - time: When this value was recorded.
    ///   - value: The value, in the unit of its series.
    public init(time: Date, value: Double) {
        self.time = time
        self.value = value
    }

    /// A series from individual readings, averaged over ``windowSeconds``-long windows.
    /// Readings that aren't positive and finite are left out: a stretch without a stride has no samples.
    ///
    /// - Parameter readings: Times and values, in any order.
    /// - Returns: One sample per window that has a reading, in time order.
    public static func averaged(_ readings: [(time: Date, value: Double)]) -> [RunningDynamicsSample] {
        WindowAverage.average(readings.filter { $0.value.isFinite && $0.value > 0 }, everySeconds: windowSeconds)
            .map { RunningDynamicsSample(time: $0.time, value: $0.value) }
    }
}
