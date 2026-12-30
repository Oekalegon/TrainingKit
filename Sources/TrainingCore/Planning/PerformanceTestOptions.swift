/// The performance tests a generated plan should have (TRN-59), see ``PlanRequest/performanceTests``.
///
/// The tests follow the target race (``PerformanceTestSchedule``):
///
/// | Target race | Hard tests, alternating | Drift run |
/// |---|---|---|
/// | trail, or an ultra | climb time trial, 30-minute threshold test | 60 minutes (90 for an ultra) |
/// | up to 10.5 km | 3 km time trial (up to 7.5 km) or 5 km, 30-minute threshold test | none |
/// | longer | 30-minute threshold test | 60 minutes |
public struct PerformanceTestOptions: Sendable, Hashable {
    /// Whether the plan starts with the maximum heart rate test, in place of its first hard session.
    public var includesMaxHeartRateTest: Bool

    /// Creates the options.
    ///
    /// - Parameter includesMaxHeartRateTest: Whether to start with the maximum heart rate test; defaults to `false`.
    public init(includesMaxHeartRateTest: Bool = false) {
        self.includesMaxHeartRateTest = includesMaxHeartRateTest
    }

    /// The tests a plan towards `race` repeats, so a caller can say beforehand what it will get: the hard
    /// tests in the order they take turns, then the drift run when there is one, with its length as its
    /// parameter's default. The maximum heart rate test is not among them, as it is done once.
    public static func templates(for race: Race) -> [WorkoutTemplate] {
        let (hard, drift) = PerformanceTestSchedule.templates(for: race)
        return hard + (drift.map { [$0] } ?? [])
    }
}
