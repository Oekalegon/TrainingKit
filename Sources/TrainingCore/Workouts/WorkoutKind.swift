/// The kind of workout a template makes (MVP2-162): the level between sport and the athlete's folders in the workout
/// libraries and pickers. It comes from what the template already says, its ``WorkoutPurpose`` and ``SessionType``, so every
/// template sorts itself; to move one to another kind, change its session type.
public enum WorkoutKind: String, CaseIterable, Sendable, Codable, Comparable {
    /// Easy and recovery runs.
    case easy
    /// Long runs.
    case long
    /// Tempo runs.
    case tempo
    /// Interval sessions.
    case interval
    /// Hill repeats.
    case hills
    /// The field and performance tests.
    case test
    /// Races.
    case race
    /// A template without a session type.
    case other

    /// The kind of a template with this purpose and session type: a test by its purpose, otherwise by its session type.
    public init(purpose: WorkoutPurpose, sessionType: SessionType?) {
        switch purpose {
        case .maxHRTest, .lthrTest, .climbTimeTrial, .timeTrial3K, .timeTrial5K, .driftRun:
            self = .test
            return
        case .general:
            break
        }
        switch sessionType {
        case .easy, .recovery: self = .easy
        case .long: self = .long
        case .tempo: self = .tempo
        case .interval: self = .interval
        case .hillRepeats: self = .hills
        case .race: self = .race
        case nil: self = .other
        }
    }

    /// The order in libraries: from easy to hard, then tests, races and the rest.
    public static func < (lhs: WorkoutKind, rhs: WorkoutKind) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}
