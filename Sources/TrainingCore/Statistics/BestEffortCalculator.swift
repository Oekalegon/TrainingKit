import Foundation

/// Finds the fastest stretch of each ``BestEffortDistance`` within a run, from its ``Activity/speed``
/// stream (IOS-139).
///
/// Distance is the speed stream integrated over time, so it can differ slightly from
/// ``Activity/distanceMeters``: a race of exactly 10 km may fall just short of a 10 km effort. A
/// stretch between samples further apart than ``gapThresholdSeconds`` is a pause and adds no
/// distance, while an effort's time is elapsed time, so resting inside an effort never helps it.
///
/// Only running has best efforts; other sports compare over other distances.
public struct BestEffortCalculator: Sendable {
    /// Samples further apart than this, in seconds, are a pause. Tighter than
    /// ``StatisticsCalculator``'s, because distance filled in across a pause would make an effort
    /// look faster than it was.
    public var gapThresholdSeconds: TimeInterval
    /// Faster readings than this, in meters per second, are GPS glitches and are capped.
    public var maximumMetersPerSecond: Double

    /// Creates a calculator.
    ///
    /// - Parameters:
    ///   - gapThresholdSeconds: Samples further apart than this, in seconds, add no distance.
    ///   - maximumMetersPerSecond: The speed readings are capped at, in meters per second.
    public init(gapThresholdSeconds: TimeInterval = 15, maximumMetersPerSecond: Double = 12) {
        self.gapThresholdSeconds = gapThresholdSeconds
        self.maximumMetersPerSecond = maximumMetersPerSecond
    }

    /// The best efforts of `activity`.
    ///
    /// - Parameter activity: The activity to search.
    /// - Returns: One effort per distance the activity covers, shortest first; empty for a sport other
    ///   than running or an activity without enough speed samples.
    public func bestEfforts(of activity: Activity) -> [BestEffort] {
        guard activity.sport == .running else { return [] }
        let speed = activity.speed
            .filter { $0.metersPerSecond.isFinite }
            .map { SpeedSample(time: $0.time, metersPerSecond: min(max($0.metersPerSecond, 0), maximumMetersPerSecond)) }
            .sorted { $0.time < $1.time }
        let track = DistanceTrack(speed: speed, gapThresholdSeconds: gapThresholdSeconds)
        return BestEffortDistance.allCases.compactMap { distance in
            track.fastestStretch(meters: distance.meters).map {
                BestEffort(
                    distanceMeters: distance.meters, startOffset: $0.start.timeIntervalSince(activity.start),
                    duration: $0.seconds
                )
            }
        }
    }
}
