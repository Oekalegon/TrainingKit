import TrainingCore
import Foundation

#if canImport(HealthKit)
import HealthKit

extension RecordedElevation {
    /// The ascent and descent in a workout's metadata, or `nil` when it holds neither.
    init?(healthKitMetadata metadata: [String: Any]?) {
        func meters(_ key: String) -> Double? {
            guard let quantity = metadata?[key] as? HKQuantity, quantity.is(compatibleWith: .meter()) else { return nil }
            let value = quantity.doubleValue(for: .meter())
            return value.isFinite ? value : nil
        }
        let gain = meters(HKMetadataKeyElevationAscended)
        let loss = meters(HKMetadataKeyElevationDescended)
        guard gain != nil || loss != nil else { return nil }
        self.init(gainMeters: gain, lossMeters: loss)
    }
}

/// Reads a workout's cadence and running dynamics, and the device's elevation totals.
///
/// HealthKit has no running cadence, so for running, walking and hiking it is the step count per
/// `CadenceSample.windowSeconds` window, over the time within the window that steps were counted.
/// A ride's cadence is HealthKit's cycling cadence. Other sports have none.
///
/// Needs read access to workouts, step count and cycling cadence, all in
/// ``HealthKitAuthorization/readTypes``. HealthKit doesn't say whether access was refused: a refused
/// type reads as no cadence, and only a re-import (Force Full Resync) asks again.
public struct HealthKitSeriesReader: WorkoutSeriesReading {
    /// How long after a workout ends missing cadence still counts as "not arrived yet".
    static let settlingInterval: TimeInterval = 60 * 60
    /// A window with steps counted for less than this says too little to give a rate.
    static let minimumStepSeconds: TimeInterval = 3

    static let accessCheckTypes: Set<HKObjectType> = [
        HKObjectType.workoutType(), HKQuantityType(.stepCount), HKQuantityType(.cyclingCadence),
        HKQuantityType(.runningVerticalOscillation), HKQuantityType(.runningGroundContactTime),
        HKQuantityType(.runningStrideLength),
    ]

    private let healthStore: HKHealthStore
    private let now: @Sendable () -> Date

    /// Creates a reader; the caller is responsible for requesting authorization first.
    public init(healthStore: HKHealthStore) {
        self.init(healthStore: healthStore, now: { .now })
    }

    /// Creates a reader that takes the current time from `now`, for tests.
    init(healthStore: HKHealthStore, now: @escaping @Sendable () -> Date) {
        self.healthStore = healthStore
        self.now = now
    }

    /// See `WorkoutSeriesReading.series(ofWorkouts:)`. Throws while access hasn't been asked for.
    public func series(ofWorkouts ids: [UUID]) async throws -> [UUID: WorkoutSeries] {
        let access = try await healthStore.statusForAuthorizationRequest(toShare: [], read: Self.accessCheckTypes)
        guard access == .unnecessary else { throw AccessNotRequested() }
        let workouts = try await HKSampleQueryDescriptor(
            predicates: [.workout(HKQuery.predicateForObjects(with: Set(ids)))],
            sortDescriptors: []
        ).result(for: healthStore)
        var result = Dictionary(ids.map { ($0, WorkoutSeries(cadence: [])) }) { first, _ in first }
        for workout in workouts {
            try Task.checkCancellation()
            guard let cadence = await cadenceOrNil(for: workout),
                  let dynamics = await runningDynamicsOrNil(for: workout) else {
                result[workout.uuid] = nil
                continue
            }
            result[workout.uuid] = WorkoutSeries(
                cadence: cadence, runningDynamics: dynamics, recordedElevation: RecordedElevation(healthKitMetadata: workout.metadata)
            )
        }
        return result
    }

    /// The workout's cadence, or `nil` when it should be read again later: the query failed, or the
    /// workout ended recently and has none yet.
    func cadenceOrNil(for workout: HKWorkout) async -> [CadenceSample]? {
        do {
            let samples: [CadenceSample]
            switch workout.workoutActivityType {
            case .running, .walking, .hiking: samples = try await stepCadence(for: workout)
            case .cycling: samples = try await cyclingCadence(for: workout)
            default: return []
            }
            if samples.isEmpty, workout.endDate.addingTimeInterval(Self.settlingInterval) > now() { return nil }
            return samples
        } catch {
            Logging.importer.error(
                "cadence read failed for workout \(workout.uuid, privacy: .public): \(String(describing: error), privacy: .public)"
            )
            return nil
        }
    }

    /// The run's vertical oscillation, ground contact time and stride length, or `nil` when they should be
    /// read again later: a query failed, or the run ended recently and has none yet. Only runs have them.
    func runningDynamicsOrNil(for workout: HKWorkout) async -> RunningDynamicsSeries? {
        guard workout.workoutActivityType == .running else { return RunningDynamicsSeries() }
        do {
            async let oscillation = dynamics(.runningVerticalOscillation, unit: .meterUnit(with: .centi), for: workout)
            async let contact = dynamics(.runningGroundContactTime, unit: .secondUnit(with: .milli), for: workout)
            async let stride = dynamics(.runningStrideLength, unit: .meter(), for: workout)
            let series = RunningDynamicsSeries(
                verticalOscillation: try await oscillation, groundContactTime: try await contact,
                strideLength: try await stride
            )
            if series.isEmpty, workout.endDate.addingTimeInterval(Self.settlingInterval) > now() { return nil }
            return series
        } catch {
            Logging.importer.error(
                "running dynamics read failed for workout \(workout.uuid, privacy: .public): \(String(describing: error), privacy: .public)"
            )
            return nil
        }
    }

    private func dynamics(
        _ identifier: HKQuantityTypeIdentifier, unit: HKUnit, for workout: HKWorkout
    ) async throws -> [RunningDynamicsSample] {
        RunningDynamicsSample.averaged(
            try await healthStore.readings(of: HKQuantityType(identifier), unit: unit, in: workout)
        )
    }

    private func stepCadence(for workout: HKWorkout) async throws -> [CadenceSample] {
        let window = CadenceSample.windowSeconds
        let descriptor = HKStatisticsCollectionQueryDescriptor(
            predicate: .quantitySample(
                type: HKQuantityType(.stepCount),
                predicate: HKQuery.predicateForSamples(withStart: workout.startDate, end: workout.endDate)
            ),
            options: [.cumulativeSum, .duration],
            anchorDate: workout.startDate,
            intervalComponents: DateComponents(second: Int(window))
        )
        let collection = try await descriptor.result(for: healthStore)
        var samples: [CadenceSample] = []
        collection.enumerateStatistics(from: workout.startDate, to: workout.endDate) { statistics, _ in
            guard let steps = statistics.sumQuantity()?.doubleValue(for: .count()),
                  let seconds = statistics.duration()?.doubleValue(for: .second()),
                  let perMinute = Self.stepsPerMinute(steps: steps, seconds: seconds) else { return }
            samples.append(CadenceSample(time: statistics.startDate.addingTimeInterval(window / 2), perMinute: perMinute))
        }
        return samples
    }

    /// The step rate of one window, or `nil` when no steps were counted for long enough.
    static func stepsPerMinute(steps: Double, seconds: TimeInterval) -> Double? {
        let counted = min(seconds, CadenceSample.windowSeconds)
        guard steps > 0, counted >= minimumStepSeconds else { return nil }
        return steps / counted * 60
    }

    private func cyclingCadence(for workout: HKWorkout) async throws -> [CadenceSample] {
        let readings = try await healthStore.readings(
            of: HKQuantityType(.cyclingCadence), unit: HKUnit.count().unitDivided(by: .minute()), in: workout
        )
        return CadenceSample.averaged(readings)
    }

    /// Thrown while access hasn't been asked for.
    struct AccessNotRequested: Error {}
}
#endif
