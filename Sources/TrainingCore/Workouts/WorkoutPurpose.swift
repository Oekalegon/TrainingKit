/// What a ``StructuredWorkout`` is for, beyond the training it gives (MVP2-153).
///
/// Most workouts are ``general``: they're done for the training. A field test is done to measure the
/// athlete, and the result will be read from the activity linked to its plan (MVP2-154). The purpose is carried from
/// a ``WorkoutTemplate`` to the workouts it instantiates, and doesn't change the workout's estimated
/// or recorded load.
public enum WorkoutPurpose: String, Sendable, Codable, Hashable, CaseIterable {
    /// An ordinary workout, done for the training.
    case general
    /// A maximum-heart-rate field test: after a warm-up, three hard efforts with short recoveries and
    /// an all-out final effort. The result is the highest heart rate reached.
    case maxHRTest
    /// Friel's 30-minute lactate-threshold-heart-rate field test: after a warm-up, 30 minutes all-out.
    /// The result is the average heart rate over the last 20 minutes of the effort.
    case lthrTest
    /// A climb time trial (TRN-54): after an open warm-up to the foot of a climb, the climb as fast as
    /// possible, ended by hand at the top. The result is the time it took, comparable only on the same
    /// climb.
    case climbTimeTrial
    /// A 3 km time trial (TRN-54): the distance as fast as possible. The result is the time.
    case timeTrial3K
    /// A 5 km time trial (TRN-54): the distance as fast as possible. The result is the time.
    case timeTrial5K
    /// A drift run (TRN-54): a steady run in zone 2. The result is how much the heart rate drifted
    /// against the pace from the first half to the second.
    case driftRun

    /// Reads a purpose, taking one a later version added as ``general``, so that the workout or
    /// template carrying it can still be read.
    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        self = WorkoutPurpose(rawValue: value) ?? .general
    }
}
