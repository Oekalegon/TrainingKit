import Foundation

/// The weather of workouts imported before it was read (IOS-137).
extension TrainingModel {
    /// Reads ``Activity/weather`` for every stored HealthKit workout that never had it read, and reloads
    /// ``activities`` if any got one. Call it once the app has launched; later calls only ask about
    /// workouts this device couldn't find.
    ///
    /// Weather doesn't feed the training load, so nothing is recomputed. A join takes its pieces' weather.
    /// Serialized with imports through the same queue.
    ///
    /// - Returns: How many activities were updated.
    /// - Throws: Whatever the reader or the activity store throws.
    @discardableResult
    public func backfillWeather(using reader: any WorkoutWeatherReading) async throws -> Int {
        var count = 0
        try await runQueued {
            let missing = try await self.stores.activityStore.workoutsWithoutWeather()
            guard !missing.isEmpty else { return }
            let found = try await reader.weather(ofWorkouts: Array(missing.keys))
            var updates: [UUID: Weather] = [:]
            for (workoutID, weather) in found {
                if let activityID = missing[workoutID] { updates[activityID] = weather }
            }
            count = try await self.stores.activityStore.setWeather(updates)
            guard count > 0 else { return }
            _ = try await self.refreshJoins(containing: Array(updates.keys))
            if let range = self.loadedRange {
                self.activities = try await self.stores.activityStore.activities(in: range)
            }
        }
        return count
    }
}
