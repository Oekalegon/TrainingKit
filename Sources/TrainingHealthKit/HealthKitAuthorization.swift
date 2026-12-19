#if canImport(HealthKit)
import HealthKit

/// Requests the read authorizations `TrainingHealthKit` needs.
///
/// No write scopes in MVP 1 — import and athlete pre-fill are both read-only.
public enum HealthKitAuthorization {
    /// The HealthKit types this package reads: workouts, heart rate (during a workout and at
    /// rest, from which the resting heart rate is derived rather than reading Apple's own value), date of birth, and biological sex, and the distance types (running and walking,
    /// cycling, swimming, rowing), which a workout's steps summarise (MVP2-146), and the speed types
    /// (running, cycling), whose samples draw the pace chart and feed the pace forecasts: without
    /// distance a step has its times and heart rate but no distance or pace, and without speed an
    /// activity has no pace chart; and workout routes (`HKSeriesType.workoutRoute()`, MAC-108), which
    /// give an activity its route and `GeographicBounds`; and step counts and cycling cadence, from
    /// which the cadence series comes; and running vertical oscillation, ground contact time and stride
    /// length (IOS-129); and running and cycling power (IOS-128); and body mass, for watts per kilogram (IOS-188).
    public static var readTypes: Set<HKObjectType> {
        [
            HKSeriesType.workoutRoute(),
            HKObjectType.workoutType(),
            HKQuantityType(.heartRate),
            HKQuantityType(.distanceWalkingRunning),
            HKQuantityType(.distanceCycling),
            HKQuantityType(.distanceSwimming),
            HKQuantityType(.distanceRowing),
            HKQuantityType(.runningSpeed),
            HKQuantityType(.cyclingSpeed),
            HKQuantityType(.stepCount),
            HKQuantityType(.cyclingCadence),
            HKQuantityType(.runningVerticalOscillation),
            HKQuantityType(.runningGroundContactTime),
            HKQuantityType(.runningStrideLength),
            HKQuantityType(.runningPower),
            HKQuantityType(.cyclingPower),
            HKQuantityType(.bodyMass),
            HKCharacteristicType(.dateOfBirth),
            HKCharacteristicType(.biologicalSex),
        ]
    }

    /// Requests authorization to read ``readTypes`` from `healthStore`.
    ///
    /// - Parameter healthStore: The health store to request authorization on.
    public static func requestAuthorization(for healthStore: HKHealthStore) async throws {
        Logging.importer.debug("requestAuthorization(for:) starting")
        do {
            try await healthStore.requestAuthorization(toShare: [], read: readTypes)
            Logging.importer.debug("requestAuthorization(for:) returned successfully")
        } catch {
            Logging.importer.debug("requestAuthorization(for:) threw \(String(describing: error), privacy: .public)")
            throw error
        }
    }
}
#endif
