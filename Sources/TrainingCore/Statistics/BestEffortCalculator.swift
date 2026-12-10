import Foundation

/// Finds the fastest stretch of each ``BestEffortDistance`` within a run, from its ``Activity/speed``
/// stream (IOS-139).
///
/// Distance is the speed stream integrated over time, so it can differ slightly from
/// ``Activity/distanceMeters``, mostly by falling a little short of it at both ends. A run that falls
/// short of a distance by no more than 0.5% (or 10 m, if that is more) therefore counts as an effort
/// over it, with the whole run's time scaled up to the distance. A single stray reading is removed by
/// taking the median of each sample and its neighbours. A
/// stretch between samples further apart than ``gapThresholdSeconds`` is a pause and adds no
/// distance, while an effort's time is elapsed time, so resting inside an effort never helps it.
///
/// Only running has best efforts; other sports compare over other distances.
public struct BestEffortCalculator: Sendable {
    /// Samples further apart than this, in seconds, are a pause. Tighter than
    /// ``StatisticsCalculator``'s, because distance filled in across a pause would make an effort
    /// look faster than it was.
    public let gapThresholdSeconds: TimeInterval
    /// Faster readings than this, in meters per second, are GPS glitches and are capped.
    public let maximumMetersPerSecond: Double

    /// Creates a calculator.
    ///
    /// - Parameters:
    ///   - gapThresholdSeconds: Samples further apart than this, in seconds, add no distance.
    ///   - maximumMetersPerSecond: The speed readings are capped at, in meters per second.
    ///
    /// A value that isn't greater than zero is replaced by its default.
    public init(gapThresholdSeconds: TimeInterval = 15, maximumMetersPerSecond: Double = 12) {
        self.gapThresholdSeconds = gapThresholdSeconds > 0 ? gapThresholdSeconds : 15
        self.maximumMetersPerSecond = maximumMetersPerSecond > 0 ? maximumMetersPerSecond : 12
    }

    /// The best efforts of `activity`.
    ///
    /// - Parameter activity: The activity to search.
    /// - Returns: One effort per distance the activity covers, shortest first; empty for a sport other
    ///   than running or an activity without enough speed samples.
    public func bestEfforts(of activity: Activity) -> [BestEffort] {
        guard activity.sport == .running else { return [] }
        let speed = cleaned(activity.speed)
        guard let first = speed.first, let last = speed.last else { return [] }
        let track = DistanceTrack(speed: speed, gapThresholdSeconds: gapThresholdSeconds)
        return BestEffortDistance.allCases.compactMap { distance in
            let meters = distance.meters
            var stretch = track.fastestStretch(meters: meters)
            if stretch == nil, track.totalMeters > 0, meters - track.totalMeters <= max(meters * 0.005, 10) {
                let seconds = last.time.timeIntervalSince(first.time) * meters / track.totalMeters
                stretch = (first.time, seconds)
            }
            return stretch.map {
                BestEffort(
                    distanceMeters: meters, startOffset: $0.start.timeIntervalSince(activity.start), duration: $0.seconds
                )
            }
        }
    }

    /// The readings distance is integrated from: in time order, without non-finite ones, each replaced
    /// by the median of itself and its two neighbours (the lower of the two where there is only one
    /// neighbour, as at the ends or beside a pause), and capped.
    func cleaned(_ speed: [SpeedSample]) -> [SpeedSample] {
        let sorted = speed.filter { $0.metersPerSecond.isFinite }.sorted { $0.time < $1.time }
        return sorted.indices.map { index in
            let sample = sorted[index]
            let window = sorted[max(index - 1, 0)...min(index + 1, sorted.count - 1)]
                .filter { abs($0.time.timeIntervalSince(sample.time)) <= gapThresholdSeconds }
                .map(\.metersPerSecond)
                .sorted()
            let median = window[(window.count - 1) / 2]
            return SpeedSample(time: sample.time, metersPerSecond: min(max(median, 0), maximumMetersPerSecond))
        }
    }
}
