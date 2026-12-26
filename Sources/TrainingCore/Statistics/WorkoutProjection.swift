import Foundation

/// The distance and duration a planned ``StructuredWorkout`` is expected to produce, from
/// ``StatisticsCalculator/projection(for:athlete:)`` (the pace model alone) or
/// ``StatisticsCalculator/projection(for:athlete:paceHistory:before:excluding:)`` (forecast from the
/// athlete's earlier workouts).
public struct WorkoutProjection: Sendable, Hashable {
    /// The expected distance in meters, or `nil` when it couldn't be derived — the athlete has no
    /// current heart-rate zone settings, so step intensities (and hence paces) are unknown.
    public let distanceMeters: Double?
    /// The expected duration in seconds.
    public let duration: TimeInterval
    /// How many earlier activities the paces were forecast from (see ``PaceHistory``); `0` when
    /// the projection rests on ``AthleteProfile/paceModel`` alone.
    public let matchedActivityCount: Int
    /// The distance at the slower and faster end of the matched activities' paces; `nil` when too few
    /// of them say how much the pace varies.
    public let distanceRangeMeters: ClosedRange<Double>?
    /// The duration at the faster and slower end of those paces; `nil` as ``distanceRangeMeters``.
    public let durationRange: ClosedRange<TimeInterval>?

    /// Creates a workout projection.
    ///
    /// - Parameters:
    ///   - distanceMeters: The expected distance, if it could be derived.
    ///   - duration: The expected duration in seconds.
    ///   - matchedActivityCount: How many earlier activities the paces were forecast from.
    ///   - distanceRangeMeters: The distance at the slower and faster paces, if known.
    ///   - durationRange: The duration at the faster and slower paces, if known.
    public init(
        distanceMeters: Double?, duration: TimeInterval, matchedActivityCount: Int = 0,
        distanceRangeMeters: ClosedRange<Double>? = nil, durationRange: ClosedRange<TimeInterval>? = nil
    ) {
        self.distanceMeters = distanceMeters
        self.duration = duration
        self.matchedActivityCount = matchedActivityCount
        self.distanceRangeMeters = distanceRangeMeters
        self.durationRange = durationRange
    }
}
