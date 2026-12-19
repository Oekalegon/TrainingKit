import Foundation
import TrainingCore

/// Everything ``HealthKitAthleteReader`` could pre-fill an `AthleteProfile` with, in one read.
///
/// Every field is optional independently — HealthKit authorization is granted per data type, and
/// the user may have denied one type while allowing others, or simply never recorded it (e.g. no
/// resting-heart-rate samples yet).
public struct HealthKitAthleteSnapshot: Sendable, Hashable {
    /// Resting heart rate, in beats per minute: the low percentile of each day's heart rate samples,
    /// then the median over the trailing 1–2 week window (see `RestingHeartRateSmoother`), rather than
    /// Apple's own resting heart rate value or a single latest sample.
    public let restingHeartRateBPM: Double?
    /// The athlete's biological sex, if HealthKit has one on record.
    public let biologicalSex: BiologicalSex?
    /// Maximum heart rate estimated from date of birth via `TanakaHRMaxEstimator` — HealthKit
    /// never reports HRmax directly.
    public let estimatedMaxHeartRateBPM: Double?
    /// The athlete's date of birth, if HealthKit has one on record (MVP2-124). The same value
    /// ``estimatedMaxHeartRateBPM`` is estimated from.
    public let dateOfBirth: Date?
    /// The body mass readings of the last two years, one a day (the day's last), oldest first (IOS-188); empty when none
    /// were found or reading them wasn't allowed.
    public let bodyMassReadings: [BodyMassReading]

    /// Creates an athlete snapshot.
    ///
    /// - Parameters:
    ///   - restingHeartRateBPM: The smoothed resting heart rate, if any readings were found.
    ///   - biologicalSex: The athlete's biological sex, if known.
    ///   - estimatedMaxHeartRateBPM: Maximum heart rate estimated from date of birth, if known.
    ///   - dateOfBirth: The athlete's date of birth, if known; defaults to `nil`.
    ///   - bodyMassReadings: The recent body mass readings; defaults to none.
    public init(
        restingHeartRateBPM: Double?,
        biologicalSex: BiologicalSex?,
        estimatedMaxHeartRateBPM: Double?,
        dateOfBirth: Date? = nil,
        bodyMassReadings: [BodyMassReading] = []
    ) {
        self.restingHeartRateBPM = restingHeartRateBPM
        self.biologicalSex = biologicalSex
        self.estimatedMaxHeartRateBPM = estimatedMaxHeartRateBPM
        self.dateOfBirth = dateOfBirth
        self.bodyMassReadings = bodyMassReadings
    }
}
