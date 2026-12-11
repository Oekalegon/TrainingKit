import TrainingCore
import Foundation

#if canImport(HealthKit)
import HealthKit

extension HKHealthStore {
    /// The samples of `type` during `workout`, in time order; a series is one sample.
    func quantitySamples(of type: HKQuantityType, in workout: HKWorkout) async throws -> [HKQuantitySample] {
        let predicate = HKQuery.predicateForSamples(withStart: workout.startDate, end: workout.endDate)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: type, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate)]
        )
        let samples = try await descriptor.result(for: self)
        Logging.importer.debug(
            """
            quantitySamples(of:in:) \(type.identifier, privacy: .public) workout \(workout.uuid, privacy: .public) \
            window \(workout.startDate, privacy: .public)...\(workout.endDate, privacy: .public) \
            source \(workout.sourceRevision.source.bundleIdentifier, privacy: .public) \
            returned \(samples.count, privacy: .public) samples, \
            first \(String(describing: samples.first?.startDate), privacy: .public) \
            last \(String(describing: samples.last?.startDate), privacy: .public)
            """
        )
        return samples
    }

    /// Every reading of `type` during `workout`, series unpacked, in time order.
    func readings(of type: HKQuantityType, unit: HKUnit, in workout: HKWorkout) async throws -> [(time: Date, value: Double)] {
        try await readings(of: type, unit: unit, from: quantitySamples(of: type, in: workout))
    }

    /// The readings in `samples` of `type`, series unpacked, in time order.
    func readings(of type: HKQuantityType, unit: HKUnit, from samples: [HKQuantitySample]) async throws -> [(time: Date, value: Double)] {
        // A sample whose `count` is > 1 is a series anchor (e.g. Apple Watch/AirPods' high-frequency
        // in-workout heart rate or speed): its own `.quantity`/`.startDate` are just the series'
        // bookkeeping, and the actual per-reading values must be unpacked via
        // `HKQuantitySeriesSampleQueryDescriptor`.
        var result: [(time: Date, value: Double)] = []
        result.reserveCapacity(samples.count)
        for sample in samples {
            if sample.count > 1 {
                let series = HKQuantitySeriesSampleQueryDescriptor(
                    predicate: .quantitySample(type: type, predicate: HKQuery.predicateForObject(with: sample.uuid))
                )
                for try await reading in series.results(for: self) {
                    result.append((reading.dateInterval.start, reading.quantity.doubleValue(for: unit)))
                }
            } else {
                result.append((sample.startDate, sample.quantity.doubleValue(for: unit)))
            }
        }
        result.sort { $0.time < $1.time }
        return result
    }
}
#endif
