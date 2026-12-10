import Foundation

/// Reads the weather of workouts already imported, for the ones imported before weather was (IOS-137).
public protocol WorkoutWeatherReading: Sendable {
    /// The weather of each workout this device holds, keyed by workout id. A workout without weather has
    /// an empty ``Weather``; a workout that isn't found is left out.
    func weather(ofWorkouts ids: [UUID]) async throws -> [UUID: Weather]
}
