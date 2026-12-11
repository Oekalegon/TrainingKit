import Foundation

/// The heart-rate sensors of workouts imported before they were read.
extension TrainingModel {
    /// How many workouts the backfill reads and saves before letting an import in.
    static let heartRateSensorBatchSize = 50

    /// Reads ``Activity/heartRateSensors`` for every stored HealthKit workout with heart rate that never had
    /// them read, and reloads ``activities`` as they get theirs. Call it once the app has launched; later calls
    /// only ask about workouts the reader couldn't answer for.
    ///
    /// A join takes its pieces' sensors. Works in batches, each saved before the next is read, so an
    /// interrupted run keeps what it did and an import doesn't have to wait for the whole of it. Each batch is
    /// serialized with imports through the same queue.
    ///
    /// - Parameters:
    ///   - reader: Reads the sensors from the workouts' source, e.g. `HealthKitHeartRateSensorReader`.
    ///   - today: The day to recompute as of, when a join was rebuilt.
    /// - Returns: How many activities were updated.
    /// - Throws: Whatever the reader or the activity store throws.
    @discardableResult
    public func backfillHeartRateSensors(using reader: any WorkoutHeartRateSensorReading, asOf today: Date = .now) async throws -> Int {
        let missing = try await stores.activityStore.workoutsWithoutHeartRateSensors()
        let workoutIDs = Array(missing.keys)
        var count = 0
        for first in stride(from: 0, to: workoutIDs.count, by: Self.heartRateSensorBatchSize) {
            try Task.checkCancellation()
            let batch = Array(workoutIDs[first..<min(first + Self.heartRateSensorBatchSize, workoutIDs.count)])
            try await runQueued {
                let found = try await reader.heartRateSensors(ofWorkouts: batch)
                var updates: [UUID: [HeartRateSensor]] = [:]
                for (workoutID, sensors) in found {
                    if let activityID = missing[workoutID] { updates[activityID] = sensors }
                }
                let updated = try await self.stores.activityStore.setHeartRateSensors(updates)
                count += updated
                guard updated > 0 else { return }
                // Rebuilding a join can re-apply its plan's sport, so it is recomputed from its day.
                let rebuiltDays = try await self.refreshJoins(containing: Array(updates.keys))
                if let day = rebuiltDays.min() {
                    try await self.reloadAfterJoinChange(from: day, asOf: today)
                } else if let range = self.loadedRange {
                    self.activities = try await self.stores.activityStore.activities(in: range)
                }
            }
        }
        return count
    }
}
