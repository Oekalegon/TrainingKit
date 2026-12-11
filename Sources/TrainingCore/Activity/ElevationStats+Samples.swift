import Foundation

extension ElevationStats {
    /// How far the altitude has to turn before a climb or descent counts, in meters.
    public static let defaultThresholdMeters = 3.0
    /// A longer gap between samples is a pause; the altitude change across it isn't counted.
    static let pauseGapSeconds: TimeInterval = 60

    /// Assesses total ascent and descent from an elevation series.
    ///
    /// A climb or descent runs from one turning point to the next, and a turn counts only once the
    /// altitude has moved `thresholdMeters` back from the highest or lowest point so far, so noise
    /// smaller than that adds nothing. The stretches either side of a pause (a gap of more than a
    /// minute) are assessed separately, since the altitude can drift while standing still. A lost GPS
    /// signal looks the same, so the climb or descent across a dropout that long isn't counted either.
    ///
    /// The result is only as good as the altitude: it comes from the route, which doesn't say how the
    /// device measured it.
    ///
    /// - Parameters:
    ///   - samples: The elevation series, in any order.
    ///   - thresholdMeters: The smallest change that counts; a larger value ignores more noise and
    ///     more small hills. A negative value counts as zero.
    /// - Returns: `nil` when `samples` is empty.
    public init?(samples: [ElevationSample], thresholdMeters: Double = ElevationStats.defaultThresholdMeters) {
        let sorted = samples.sorted { $0.time < $1.time }
        guard let lowest = sorted.map(\.meters).min(), let highest = sorted.map(\.meters).max() else { return nil }
        var gain = 0.0
        var loss = 0.0
        var start = sorted.startIndex
        for index in sorted.indices {
            let next = index + 1
            if next == sorted.endIndex || sorted[next].time.timeIntervalSince(sorted[index].time) > Self.pauseGapSeconds {
                let change = Self.change(in: sorted[start...index].map(\.meters), threshold: max(0, thresholdMeters))
                gain += change.gain
                loss += change.loss
                start = next
            }
        }
        self.init(gainMeters: gain, lossMeters: loss, minMeters: lowest, maxMeters: highest)
    }

    /// Total climbed and descended along one uninterrupted stretch of altitudes.
    private static func change(in altitudes: [Double], threshold: Double) -> (gain: Double, loss: Double) {
        guard let first = altitudes.first else { return (0, 0) }
        var gain = 0.0
        var loss = 0.0
        // `turn` is where the current climb or descent began, `extreme` the furthest it has got.
        // Until a first move of `threshold` there is no direction, and `low`/`high` are kept instead.
        var direction = 0.0
        var turn = first
        var extreme = first
        var low = first
        var high = first
        func add(_ delta: Double) {
            if delta > 0 { gain += delta } else { loss -= delta }
        }
        for altitude in altitudes.dropFirst() {
            if direction == 0 {
                low = min(low, altitude)
                high = max(high, altitude)
                if altitude - low >= threshold {
                    (direction, turn, extreme) = (1, low, altitude)
                } else if high - altitude >= threshold {
                    (direction, turn, extreme) = (-1, high, altitude)
                }
            } else if (altitude - extreme) * direction > 0 {
                extreme = altitude
            } else if (extreme - altitude) * direction >= threshold {
                add(extreme - turn)
                (direction, turn, extreme) = (-direction, extreme, altitude)
            }
        }
        if direction != 0 { add(extreme - turn) }
        return (gain, loss)
    }
}
