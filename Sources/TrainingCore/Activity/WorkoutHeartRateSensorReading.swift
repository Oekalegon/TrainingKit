import Foundation

/// Reads the heart-rate sensor of workouts already imported, for the ones imported before it was.
public protocol WorkoutHeartRateSensorReading: Sendable {
    /// The main heart-rate sensor of each workout, keyed by workout id. A workout whose samples say nothing
    /// about a sensor has an empty ``HeartRateSensor``; one that isn't found, whose samples can't be read, or
    /// that has none (which a refused permission also looks like) is left out.
    ///
    /// - Parameter ids: The HealthKit workout ids to read.
    /// - Returns: The sensors, keyed by workout id.
    /// - Throws: Whatever the source throws when the workouts can't be read at all.
    func heartRateSensors(ofWorkouts ids: [UUID]) async throws -> [UUID: HeartRateSensor]
}
