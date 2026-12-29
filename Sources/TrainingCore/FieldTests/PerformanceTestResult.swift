import Foundation

/// How a performance test went (TRN-57): a climb or distance time trial, a drift run or the 30-minute threshold test.
///
/// Unlike a ``FieldTestResult`` it changes no setting, so there is nothing to confirm. It is worked out from the
/// activity each time, not stored. Produced by ``PerformanceTestMeasurer`` and
/// ``TrainingModel/performanceTestResult(forActivity:measurer:)``.
public struct PerformanceTestResult: Sendable, Hashable {
    /// Which test it was.
    public let purpose: WorkoutPurpose
    /// The ``Activity`` the test was recorded in.
    public let activityID: UUID
    /// The activity's start.
    public let activityStart: Date
    /// How long the measured effort took, in seconds. For a climb or time trial this is the result itself.
    public let seconds: TimeInterval
    /// The distance of the effort, in meters; a time trial's is the test's distance. `nil` when none was recorded.
    public let distanceMeters: Double?
    /// The average heart rate over the effort, in beats per minute (for the 30-minute test over its last 20
    /// minutes, the same figure as its ``FieldTestResult``). `nil` when too little was recorded.
    public let averageHeartRateBPM: Double?
    /// The elevation climbed in the effort, in meters, if the Watch recorded it.
    public let elevationAscendedMeters: Double?
    /// A drift run only: how much of the first half's speed per heartbeat was lost by the second, as a percentage
    /// of the first. Positive means the heart rate drifted up against the pace.
    public let driftPercent: Double?
    /// Whether ``driftPercent`` used grade-adjusted speed. Compare drifts only when this matches.
    public let isGradeAdjusted: Bool
    /// Whether the effort was located from the plan or from the activity's fastest stretch, not from the steps the
    /// Watch recorded. A host app may want to ask the athlete to check such a result.
    public let isEstimated: Bool
    /// The weather during the activity, if known.
    public let weather: Weather?
    /// The tags the activity shows, such as the athlete's own "snow".
    public let tags: [ActivityTag]

    /// The average pace over the effort, in seconds per kilometer; `nil` without a distance.
    public var secondsPerKilometer: Double? {
        guard let distanceMeters, distanceMeters >= 1 else { return nil }
        return seconds / distanceMeters * 1000
    }

    /// Whether the athlete tagged the activity "snow". Falling snow in ``weather`` doesn't count, since what
    /// slows a run is snow on the ground.
    public var isSnowTagged: Bool {
        tags.contains { $0.name.caseInsensitiveCompare("snow") == .orderedSame }
    }

    /// Creates a result.
    ///
    /// - Parameters: One for each property of the same name; times are in seconds, distances and ascent in meters and
    ///   heart rate in beats per minute.
    public init(
        purpose: WorkoutPurpose, activityID: UUID, activityStart: Date, seconds: TimeInterval,
        distanceMeters: Double? = nil, averageHeartRateBPM: Double? = nil, elevationAscendedMeters: Double? = nil,
        driftPercent: Double? = nil, isGradeAdjusted: Bool = false, isEstimated: Bool = false,
        weather: Weather? = nil, tags: [ActivityTag] = []
    ) {
        self.purpose = purpose
        self.activityID = activityID
        self.activityStart = activityStart
        self.seconds = seconds
        self.distanceMeters = distanceMeters
        self.averageHeartRateBPM = averageHeartRateBPM
        self.elevationAscendedMeters = elevationAscendedMeters
        self.driftPercent = driftPercent
        self.isGradeAdjusted = isGradeAdjusted
        self.isEstimated = isEstimated
        self.weather = weather
        self.tags = tags
    }
}
