import Foundation

/// Reads the series of workouts already imported, for ``TrainingModel/backfillSeries(using:limit:asOf:)``.
public protocol WorkoutSeriesReading: Sendable {
    /// Every series of each workout, keyed by workout id.
    ///
    /// A workout the source doesn't hold has an empty ``WorkoutSeries``. One that should be asked
    /// about again (the read failed, or its data may not have arrived yet) is left out.
    ///
    /// - Parameter ids: The workouts to read.
    /// - Throws: When nothing can be read, for instance because access hasn't been asked for.
    func series(ofWorkouts ids: [UUID]) async throws -> [UUID: WorkoutSeries]

    /// The series in `kinds` of each workout, keyed by workout id, leaving the others `nil` in its
    /// ``WorkoutSeries``, so a source that can skip the queries does. A source that can't (the default
    /// forwards to ``series(ofWorkouts:)``) may return more than asked.
    ///
    /// - Parameters:
    ///   - ids: The workouts to read.
    ///   - kinds: The series wanted.
    /// - Throws: When nothing wanted can be read, for instance because access hasn't been asked for.
    func series(ofWorkouts ids: [UUID], wanting kinds: WorkoutSeriesKinds) async throws -> [UUID: WorkoutSeries]
}

extension WorkoutSeriesReading {
    /// Reads every series; see ``series(ofWorkouts:)``.
    public func series(ofWorkouts ids: [UUID], wanting kinds: WorkoutSeriesKinds) async throws -> [UUID: WorkoutSeries] {
        try await series(ofWorkouts: ids)
    }
}
