import TrainingCore

#if canImport(HealthKit)
import HealthKit

/// Reads resting heart rate, biological sex, date of birth and (via `TanakaHRMaxEstimator`, from that
/// date of birth) an estimated maximum heart rate from HealthKit, to pre-fill an `AthleteProfile`.
///
/// Never reads HRmax directly — HealthKit doesn't report one, so this always estimates from date
/// of birth instead, leaving the user to override it, per the design's Tanaka-formula-with-override
/// approach.
public struct HealthKitAthleteReader: Sendable {
    private let healthStore: HKHealthStore
    private let hrMaxEstimator: TanakaHRMaxEstimator
    private let restingHeartRateSmoother: RestingHeartRateSmoother

    /// Creates a HealthKit athlete reader.
    ///
    /// - Parameters:
    ///   - healthStore: The health store to read from; the caller is responsible for requesting
    ///     authorization first (see ``HealthKitAuthorization``).
    ///   - hrMaxEstimator: Estimates HRmax from date of birth; defaults to `TanakaHRMaxEstimator`.
    ///   - restingHeartRateSmoother: Smooths the trailing window of resting HR samples into one
    ///     value; defaults to `RestingHeartRateSmoother`.
    public init(
        healthStore: HKHealthStore,
        hrMaxEstimator: TanakaHRMaxEstimator = TanakaHRMaxEstimator(),
        restingHeartRateSmoother: RestingHeartRateSmoother = RestingHeartRateSmoother()
    ) {
        self.healthStore = healthStore
        self.hrMaxEstimator = hrMaxEstimator
        self.restingHeartRateSmoother = restingHeartRateSmoother
    }

    /// Reads everything available, treating each field independently — a denied or never-recorded
    /// data type reports `nil` for that field rather than failing the whole snapshot. HealthKit
    /// authorization is granted per data type, so a user who allows heart-rate access but denies
    /// date-of-birth (characteristic reads throw when unauthorized, unlike sample queries) must
    /// still get back the resting heart rate that *did* succeed, not an all-or-nothing failure.
    ///
    /// - Parameter today: The date to estimate HRmax as of, and the end of the resting-HR
    ///   smoothing window; injected rather than `Date()` for determinism, matching the rest of
    ///   `TrainingCore`.
    /// - Returns: Whatever could be read.
    public func snapshot(asOf today: Date) async -> HealthKitAthleteSnapshot {
        async let restingHeartRate = readSmoothedRestingHeartRateBPM(asOf: today)
        async let biologicalSex = readBiologicalSex()
        async let dateOfBirth = readDateOfBirth()
        async let bodyMass = readBodyMass(asOf: today)
        let birthDate = await dateOfBirth
        return await HealthKitAthleteSnapshot(
            restingHeartRateBPM: restingHeartRate,
            biologicalSex: biologicalSex,
            estimatedMaxHeartRateBPM: birthDate.map { hrMaxEstimator.estimatedMaxHeartRateBPM(dateOfBirth: $0, asOf: today) },
            dateOfBirth: birthDate,
            bodyMassReadings: bodyMass
        )
    }

    /// How far back body mass is read, in days: two years, so the watts per kilogram of any recent run has a mass near
    /// its date.
    static let bodyMassWindowDays = 730

    /// The body mass samples of the last ``bodyMassWindowDays`` days in kilograms, one a day (the day's last),
    /// oldest first. Anything outside ``AthleteProfile/plausibleBodyMass`` is dropped.
    ///
    /// - Note: Swallows any HealthKit error (e.g. denied authorization) into an empty list, so one field's failure
    ///   can never take down the others in ``snapshot(asOf:)``.
    private func readBodyMass(asOf today: Date) async -> [BodyMassReading] {
        let windowStart = today.addingTimeInterval(-Double(Self.bodyMassWindowDays) * 86_400)
        let predicate = HKQuery.predicateForSamples(withStart: windowStart, end: today)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: HKQuantityType(.bodyMass), predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate)]
        )
        guard let samples = try? await descriptor.result(for: healthStore) else { return [] }
        return Self.dailyReadings(samples.map {
            BodyMassReading(date: $0.startDate, kilograms: $0.quantity.doubleValue(for: .gramUnit(with: .kilo)))
        })
    }

    /// `readings` reduced to the last of each day and without the implausible ones, oldest first.
    ///
    /// - Parameter readings: The readings in any order.
    static func dailyReadings(_ readings: [BodyMassReading], calendar: Calendar = .current) -> [BodyMassReading] {
        var lastOfDay: [Date: BodyMassReading] = [:]
        for reading in readings.sorted(by: { $0.date < $1.date })
        where reading.kilograms.isFinite && AthleteProfile.plausibleBodyMass.contains(reading.kilograms) {
            lastOfDay[calendar.startOfDay(for: reading.date)] = reading
        }
        return lastOfDay.values.sorted { $0.date < $1.date }
    }

    /// Queries the trailing ``RestingHeartRateSmoother/windowInDays`` of ordinary heart rate samples
    /// and derives the resting heart rate from them: the low percentile of each day, then the median
    /// over the days (see ``RestingHeartRateSmoother/restingHeartRateBPM(fromHeartRateSamples:calendar:)``).
    ///
    /// HealthKit's own `restingHeartRate` isn't used: Apple's value doesn't match the morning pulse
    /// the Karvonen method expects. Smoothing over days rather than taking the latest day stops the
    /// zone boundaries jittering on every re-read.
    ///
    /// - Note: Swallows any HealthKit error (e.g. denied authorization) into `nil` rather than
    ///   throwing, so one field's failure can never take down the others in ``snapshot(asOf:)``.
    private func readSmoothedRestingHeartRateBPM(asOf today: Date) async -> Double? {
        let windowStart = restingHeartRateSmoother.windowStart(endingAt: today)
        let predicate = HKQuery.predicateForSamples(withStart: windowStart, end: today)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: HKQuantityType(.heartRate), predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate)]
        )
        guard let samples = try? await descriptor.result(for: healthStore) else { return nil }
        let readings = samples.map {
            (date: $0.startDate, bpm: $0.quantity.doubleValue(for: HeartRateSample.heartRateUnit))
        }
        return restingHeartRateSmoother.restingHeartRateBPM(fromHeartRateSamples: readings)
    }

    /// - Note: Swallows any HealthKit error (e.g. denied authorization) into `nil` rather than
    ///   throwing, so one field's failure can never take down the others in ``snapshot(asOf:)``.
    private func readBiologicalSex() async -> BiologicalSex? {
        guard let descriptor = try? healthStore.biologicalSex(), descriptor.biologicalSex != .notSet else { return nil }
        return BiologicalSex(healthKitBiologicalSex: descriptor.biologicalSex)
    }

    /// - Note: Swallows any HealthKit error (e.g. denied authorization) into `nil` rather than
    ///   throwing, so one field's failure can never take down the others in ``snapshot(asOf:)``.
    private func readDateOfBirth() async -> Date? {
        try? healthStore.dateOfBirthComponents().date
    }
}
#endif
