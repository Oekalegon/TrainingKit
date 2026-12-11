import Foundation

/// The cadence at a point in time during an ``Activity``.
///
/// In steps per minute (both feet) for running, walking and hiking, and in revolutions per minute
/// for cycling, like ``CadenceStats``. A stretch without movement has no samples.
public struct CadenceSample: Sendable, Codable, Hashable {
    /// How long a window the stored cadence is averaged over.
    public static let windowSeconds: TimeInterval = 10

    /// When this cadence was recorded.
    public let time: Date
    /// Steps or revolutions per minute.
    public let perMinute: Double

    /// Creates a cadence sample.
    ///
    /// - Parameters:
    ///   - time: When this cadence was recorded.
    ///   - perMinute: Steps or revolutions per minute.
    public init(time: Date, perMinute: Double) {
        self.time = time
        self.perMinute = perMinute
    }

    /// A cadence series from individual readings, averaged over ``windowSeconds``-long windows.
    /// Readings of zero (not pedaling) are left out, as a stretch without movement has no samples.
    ///
    /// - Parameter readings: Times and per-minute values, in any order.
    /// - Returns: One sample per window that has a reading, in time order.
    public static func averaged(_ readings: [(time: Date, value: Double)]) -> [CadenceSample] {
        WindowAverage.average(readings.filter { $0.value > 0 }, everySeconds: windowSeconds)
            .map { CadenceSample(time: $0.time, perMinute: $0.value) }
    }
}

extension CadenceStats {
    /// Summarizes a cadence series, or `nil` when it is empty.
    ///
    /// - Parameter samples: The cadence samples, in any order.
    public init?(samples: [CadenceSample]) {
        let values = samples.map(\.perMinute).sorted()
        guard let lowest = values.first, let highest = values.last else { return nil }
        let middle = values.count / 2
        self.init(
            min: lowest,
            max: highest,
            mean: values.reduce(0, +) / Double(values.count),
            median: values.count.isMultiple(of: 2) ? (values[middle - 1] + values[middle]) / 2 : values[middle]
        )
    }
}
