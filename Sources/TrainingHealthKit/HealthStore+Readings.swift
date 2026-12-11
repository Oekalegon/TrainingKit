import TrainingCore
import Foundation

#if canImport(HealthKit)
import HealthKit

extension HKHealthStore {
    /// The samples of `type` during `workout`, in time order; a series is one sample.
    func quantitySamples(of type: HKQuantityType, in workout: HKWorkout) async throws -> [HKQuantitySample] {
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: type, predicate: HKQuery.predicateForSamples(withStart: workout.startDate, end: workout.endDate))],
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
}
#endif
