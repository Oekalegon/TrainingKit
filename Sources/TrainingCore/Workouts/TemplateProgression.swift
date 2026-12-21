import Foundation

/// How the athlete has done a workout template over time: every completed plan made from the same ``WorkoutTemplate`` with
/// similar parameter values (IOS-134), with the activity's grade-adjusted pace and average power at the date it was done,
/// so a progression can be drawn as points over time.
///
/// **Matching.** A plan matches when its workout has the same ``StructuredWorkout/templateID`` and the same parameters, each
/// within ``tolerance`` (20 % by default) of the larger of the two values. A 40-minute tempo with a 10-minute warm-up is
/// compared with other 32 to 50-minute ones with an 8 to 12-minute warm-up, not with a 60-minute one, so each point
/// compares like with like. Measuring against the larger value makes matching symmetric: if the 36-minute run is listed
/// on the 40-minute workout, the 40-minute run is listed on the 36-minute one. A workout without a template, or without stored parameter values, matches nothing.
///
/// **Averages.** Both figures cover the whole activity (the power is the mean of its stored readings, which are equally long), since the steps of one template are the same each time. The
/// grade-adjusted pace uses the cost curve in effect on the activity's own day (``AthleteProfile/gradeCostModel(asOf:)``), as
/// everywhere else, so an older point does not move when a new curve arrives. A point has at least one of the two; an
/// activity with neither altitude nor power is left out.
public struct TemplateProgression: Sendable, Equatable {
    /// One completed run of the template.
    public struct Entry: Identifiable, Sendable, Hashable {
        /// The plan's id, which is also the entry's.
        public var id: UUID { planID }
        /// The plan that scheduled the run.
        public var planID: UUID
        /// The activity that completed it.
        public var activityID: UUID
        /// When the activity started.
        public var date: Date
        /// The grade-adjusted pace over the activity, in seconds per kilometre, or `nil` without altitude or a speed series.
        public var gradeAdjustedSecondsPerKilometer: Double?
        /// The average power in watts, or `nil` without a power series.
        public var averageWatts: Double?
    }

    /// The default relative difference a parameter may have from the reference workout's.
    public static let defaultTolerance = 0.20

    /// The runs, oldest first.
    public let entries: [Entry]
    /// The relative difference a parameter was allowed to have.
    public let tolerance: Double

    /// A progression with no runs: a workout without a template, or one never done before.
    public static let empty = TemplateProgression(entries: [], tolerance: defaultTolerance)

    private init(entries: [Entry], tolerance: Double) {
        self.entries = entries
        self.tolerance = tolerance
    }

    /// Whether any entry has a grade-adjusted pace.
    public var hasGradeAdjustedPace: Bool { entries.contains { $0.gradeAdjustedSecondsPerKilometer != nil } }
    /// Whether any entry has a power.
    public var hasPower: Bool { entries.contains { $0.averageWatts != nil } }

    /// Finds the runs of `workout`'s template.
    ///
    /// - Parameters:
    ///   - workout: The reference: the workout of the plan being shown.
    ///   - plans: Every plan to consider; only those with a ``PlannedActivity/completedActivityID`` count.
    ///   - workouts: The library workouts `plans` reference.
    ///   - activities: The activities, by id.
    ///   - athlete: Gives the grade-cost curve of each activity's day.
    ///   - tolerance: The relative difference a parameter may have; defaults to ``defaultTolerance``.
    public init(
        workout: StructuredWorkout, plans: [PlannedActivity], workouts: [StructuredWorkout],
        activities: [UUID: Activity], athlete: AthleteProfile, tolerance: Double = TemplateProgression.defaultTolerance
    ) {
        self.tolerance = tolerance
        let workoutsByID = Dictionary(workouts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<UUID>()
        var found: [Entry] = []
        for plan in plans {
            guard let activityID = plan.completedActivityID, !seen.contains(activityID), let activity = activities[activityID],
                  let other = workoutsByID[plan.workoutID],
                  Self.matches(other, workout, tolerance: tolerance) else { continue }
            let gap = GradeAdjustedPace(activity: activity, model: athlete.gradeCostModel(asOf: activity.start))?
                .secondsPerKilometer()
            let watts = Self.averageWatts(of: activity)
            guard gap != nil || watts != nil else { continue }
            seen.insert(activityID)
            found.append(Entry(
                planID: plan.id, activityID: activityID, date: activity.start,
                gradeAdjustedSecondsPerKilometer: gap, averageWatts: watts))
        }
        entries = found.sorted { $0.date < $1.date }
    }

    /// Whether `candidate` was made from the same template as `reference`, with every parameter within `tolerance` of the
    /// larger of the two values.
    static func matches(_ candidate: StructuredWorkout, _ reference: StructuredWorkout, tolerance: Double) -> Bool {
        guard let template = reference.templateID, candidate.templateID == template,
              let wanted = reference.parameterValues, let values = candidate.parameterValues,
              Set(wanted.keys) == Set(values.keys) else { return false }
        return wanted.allSatisfy { key, target in
            guard let value = values[key] else { return false }
            // Against the larger value so that matching is symmetric; a small slack keeps a value exactly on the limit
            // (32 against 40 at 20 %) from falling out through rounding.
            return abs(value - target) <= max(abs(value), abs(target)) * tolerance + 1e-9
        }
    }

    private static func averageWatts(of activity: Activity) -> Double? {
        guard let samples = activity.powerSamples, !samples.isEmpty else { return nil }
        return samples.reduce(0) { $0 + $1.watts } / Double(samples.count)
    }
}
