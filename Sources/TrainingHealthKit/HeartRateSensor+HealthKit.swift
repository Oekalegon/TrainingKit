import TrainingCore
import Foundation

#if canImport(HealthKit)
import HealthKit

extension HeartRateSensor {
    /// The sensor described by a sample's device and the name of the source that wrote it; blank
    /// values are read as absent.
    init(healthKitDevice device: HKDevice?, sourceName: String?, readingCount: Int = 0) {
        func value(_ text: String?) -> String? {
            guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text
        }
        self.init(
            name: value(device?.name), manufacturer: value(device?.manufacturer), model: value(device?.model),
            hardwareVersion: value(device?.hardwareVersion), firmwareVersion: value(device?.firmwareVersion),
            sourceName: value(sourceName), readingCount: readingCount
        )
    }

    /// The sensors behind these heart-rate samples, the one with the most readings first, or `nil` when there
    /// are no samples. A series counts as all its readings.
    static func ranked(ofHealthKitSamples samples: [HKQuantitySample]) -> [HeartRateSensor]? {
        guard !samples.isEmpty else { return nil }
        return ranked(samples.map { sample in
            HeartRateSensor(
                healthKitDevice: sample.device, sourceName: sample.sourceRevision.source.name, readingCount: sample.count
            )
        })
    }
}

/// Reads the heart-rate sensors of workouts already imported.
public struct HealthKitHeartRateSensorReader: WorkoutHeartRateSensorReading {
    private let healthStore: HKHealthStore

    /// Creates a reader; the caller is responsible for requesting authorization to read workouts and heart rate.
    ///
    /// - Parameter healthStore: The health store to read from.
    public init(healthStore: HKHealthStore) {
        self.healthStore = healthStore
    }

    /// See `WorkoutHeartRateSensorReading.heartRateSensors(ofWorkouts:)`. Only the samples are read, not the
    /// readings inside a series.
    public func heartRateSensors(ofWorkouts ids: [UUID]) async throws -> [UUID: [HeartRateSensor]] {
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.workout(HKQuery.predicateForObjects(with: Set(ids)))],
            sortDescriptors: []
        )
        let workouts = try await descriptor.result(for: healthStore)
        let sensors = try await mapBounded(workouts, maxConcurrent: 8) { workout -> (UUID, [HeartRateSensor]?) in
            do {
                let samples = try await healthStore.quantitySamples(of: HKQuantityType(.heartRate), in: workout)
                return (workout.uuid, HeartRateSensor.ranked(ofHealthKitSamples: samples))
            } catch {
                Logging.importer.error(
                    "heart rate sensors read failed for workout \(workout.uuid, privacy: .public): \(String(describing: error), privacy: .public); asking again next time"
                )
                return (workout.uuid, nil)
            }
        }
        return Dictionary(sensors.compactMap { id, found in found.map { (id, $0) } }) { first, _ in first }
    }
}
#endif
