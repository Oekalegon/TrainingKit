import Foundation

/// What a workout's source holds besides its route: cadence over time and the device's own
/// elevation totals.
public struct WorkoutSeries: Sendable, Hashable {
    /// The cadence series; empty when the source has none.
    public var cadence: [CadenceSample]
    /// The device's ascent and descent, if it recorded any.
    public var recordedElevation: RecordedElevation?

    /// Creates a reading.
    ///
    /// - Parameters:
    ///   - cadence: The cadence series.
    ///   - recordedElevation: The device's ascent and descent.
    public init(cadence: [CadenceSample], recordedElevation: RecordedElevation? = nil) {
        self.cadence = cadence
        self.recordedElevation = recordedElevation
    }
}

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
