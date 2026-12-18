import Foundation

/// The highest mean power an activity held for one duration, and the heart rate it ended at (IOS-185).
public struct BestMeanPower: Sendable, Codable, Hashable {
    /// How long the effort lasted, in seconds.
    public let durationSeconds: TimeInterval
    /// The mean power over it, in watts.
    public let watts: Double
    /// Seconds from ``Activity/start`` to the moment the effort began.
    public let startOffset: TimeInterval
    /// The mean heart rate over the last ``PowerEffortCalculator/endHeartRateSeconds`` of the effort; `nil` without
    /// heart rate there. An effort that ended at or above the lactate threshold heart rate was maximal, which is what
    /// a critical-power fit needs to know.
    public let endHeartRate: Double?

    /// Creates a best mean power.
    public init(durationSeconds: TimeInterval, watts: Double, startOffset: TimeInterval, endHeartRate: Double?) {
        self.durationSeconds = durationSeconds
        self.watts = watts
        self.startOffset = startOffset
        self.endHeartRate = endHeartRate
    }
}

/// A stretch of an activity where the power barely varied, long enough for the heart rate to settle on it (IOS-185).
public struct SteadyStretch: Sendable, Codable, Hashable {
    /// Seconds from ``Activity/start`` to the start of the stretch.
    public let startOffset: TimeInterval
    /// How long it lasted, in seconds.
    public let duration: TimeInterval
    /// The mean power over it, in watts.
    public let meanWatts: Double
    /// The mean heart rate from ``PowerEffortCalculator/heartRateLagSeconds`` after it started, to leave out the
    /// lag; `nil` without heart rate there.
    public let meanHeartRate: Double?
    /// The mean speed, in metres per second; `nil` without speed readings.
    public let meanSpeed: Double?
    /// The mean grade as a fraction (0.02 is 2 %); `nil` without altitude and speed readings.
    public let meanGrade: Double?

    /// Creates a steady stretch.
    public init(
        startOffset: TimeInterval, duration: TimeInterval, meanWatts: Double, meanHeartRate: Double?,
        meanSpeed: Double?, meanGrade: Double?
    ) {
        self.startOffset = startOffset
        self.duration = duration
        self.meanWatts = meanWatts
        self.meanHeartRate = meanHeartRate
        self.meanSpeed = meanSpeed
        self.meanGrade = meanGrade
    }
}

/// What an activity's power says about the athlete's threshold, kept per activity so the weekly estimate reads these
/// instead of every sample again (IOS-185, `docs/design/power-zones.md`).
public struct PowerEfforts: Sendable, Codable, Hashable {
    /// The best mean power for each of ``PowerEffortCalculator/durations`` the activity is long enough for, shortest
    /// first.
    public let bestMeanPowers: [BestMeanPower]
    /// The steady stretches, in time order.
    public let steadyStretches: [SteadyStretch]

    /// Creates the efforts.
    public init(bestMeanPowers: [BestMeanPower], steadyStretches: [SteadyStretch]) {
        self.bestMeanPowers = bestMeanPowers
        self.steadyStretches = steadyStretches
    }
}
