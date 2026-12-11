import Foundation

/// Reads the series of workouts already imported, for ``TrainingModel/backfillSeries(using:limit:asOf:)``.
public protocol WorkoutSeriesReading: Sendable {
    /// The series of each workout, keyed by workout id.
    ///
    /// A workout the source doesn't hold has an empty ``WorkoutSeries``. One that should be asked
    /// about again (the read failed, or its data may not have arrived yet) is left out.
    ///
    /// - Throws: When nothing can be read, for instance because access hasn't been asked for.
    func series(ofWorkouts ids: [UUID]) async throws -> [UUID: WorkoutSeries]
}
