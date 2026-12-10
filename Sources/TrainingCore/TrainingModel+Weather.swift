import Foundation

/// The weather of workouts imported before it was read (IOS-137).
extension TrainingModel {
    /// Reads ``Activity/weather`` for every stored HealthKit workout that never had it read, and reloads
    /// ``activities`` if any got one. Call it once the app has launched; later calls only ask about
    /// workouts this device couldn't find.
    ///
    /// A join takes its pieces' weather. Weather doesn't feed the training load, but rebuilding a join can
    /// re-apply its plan's sport, so a rebuilt join is recomputed from its day. Serialized with imports through
    /// the same queue.
    ///
    /// - Parameters:
    ///   - reader: Reads the weather from the workouts' source, e.g. `HealthKitWeatherReader`.
    ///   - today: The day to recompute as of, when a join was rebuilt.
    /// - Returns: How many activities were updated.
    /// - Throws: Whatever the reader or the activity store throws.
    @discardableResult
    public func backfillWeather(using reader: any WorkoutWeatherReading, asOf today: Date = .now) async throws -> Int {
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
            let rebuiltDays = try await self.refreshJoins(containing: Array(updates.keys))
            if let day = rebuiltDays.min() {
                try await self.reloadAfterJoinChange(from: day, asOf: today)
            } else if let range = self.loadedRange {
                self.activities = try await self.stores.activityStore.activities(in: range)
            }
        }
        return count
    }
}
