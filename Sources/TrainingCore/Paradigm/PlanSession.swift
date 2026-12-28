import Foundation

/// One planned session as the paradigm rules of ``PlanEvaluator`` see it.
///
/// The evaluator works on already-described sessions, not on workouts, so it stays a pure function;
/// ``PlannedIntensityClassifier/session(on:for:athlete:)`` builds one from a ``StructuredWorkout``.
///
/// ``isLongRun`` comes from the workout's own tag, ``StructuredWorkout/sessionType`` (MVP5-139), not
/// from the day it is planned on, so the day assignment of ``DayAssigner`` and the flag only agree when
/// the generator picks a long-tagged workout for each ``RunType/long`` assignment.
public struct PlanSession: Sendable, Codable, Hashable {
    private enum CodingKeys: String, CodingKey {
        case day, seconds, intensity, speed, isLongRun, isBlockSession, isRecoveryRun
    }

    /// Decodes a session; the flags are optional and default to `false`.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        day = try container.decode(Date.self, forKey: .day)
        seconds = try container.decode(TimeInterval.self, forKey: .seconds)
        intensity = try container.decode(IntensityCategory.self, forKey: .intensity)
        speed = try container.decode(SpeedLevel.self, forKey: .speed)
        isLongRun = try container.decodeIfPresent(Bool.self, forKey: .isLongRun) ?? false
        isBlockSession = try container.decodeIfPresent(Bool.self, forKey: .isBlockSession) ?? false
        isRecoveryRun = try container.decodeIfPresent(Bool.self, forKey: .isRecoveryRun) ?? false
    }

    /// The calendar day of the session, day-granular in the same timezone as the metrics it is
    /// evaluated with.
    public let day: Date
    /// The planned duration in seconds; the weight of the session in a distribution.
    public let seconds: TimeInterval
    /// The session's intensity from its time in zones.
    public let intensity: IntensityCategory
    /// The session's fastest work, independent of `intensity`.
    public let speed: SpeedLevel
    /// Whether this is a long run: the workout it was made from is tagged ``SessionType/long``. It says nothing about intensity: a long run is
    /// easy by ``intensity`` but may still count towards hard-session spacing, see
    /// ``TrainingParadigm/spacesLongRunsAsHard``.
    public let isLongRun: Bool
    /// Whether this is the second hard session on the day of a special block (MVP5-161). The
    /// evaluator leaves it out of ``PlanRule/hardSessionSpacing`` and ``PlanRule/hardSessionsPerMicro``,
    /// since the athlete asked for the block; the first session of the day counts as usual.
    public let isBlockSession: Bool
    /// Whether this is a recovery run: a run tagged ``SessionType/recovery``. A short one is meant for a tired day, so low form on
    /// it is a warning, not a risk (``PlanRule/tsbBand``).
    public let isRecoveryRun: Bool

    /// Creates a planned session.
    ///
    /// - Parameters:
    ///   - day: The calendar day of the session.
    ///   - seconds: The planned duration in seconds.
    ///   - intensity: The session's intensity from its time in zones.
    ///   - speed: The session's fastest work.
    ///   - isLongRun: Whether this is the long run of its micro; defaults to `false`.
    ///   - isBlockSession: Whether this is the second hard session of a special block's day; defaults to `false`.
    ///   - isRecoveryRun: Whether this is a recovery run; defaults to `false`.
    public init(day: Date, seconds: TimeInterval, intensity: IntensityCategory, speed: SpeedLevel, isLongRun: Bool = false, isBlockSession: Bool = false, isRecoveryRun: Bool = false) {
        self.day = day
        self.seconds = seconds
        self.intensity = intensity
        self.speed = speed
        self.isLongRun = isLongRun
        self.isBlockSession = isBlockSession
        self.isRecoveryRun = isRecoveryRun
    }
}
