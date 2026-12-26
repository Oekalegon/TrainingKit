import Foundation
import TrainingCore

/// How the tools forecast planned sessions, the way the app does: paces learned from the athlete's earlier
/// workouts (``PaceHistory``) and loads corrected by what completed plans scored
/// (``LinkedActivityRefinedEstimator``).
enum ToolForecast {
    /// How far back paces are learned from, in days; the same as the app.
    static let paceHistoryDays = 180

    /// The paces of the last ``paceHistoryDays`` days of activities.
    static func paceHistory(_ context: ToolContext) async throws -> PaceHistory {
        let start = context.today.addingTimeInterval(-Double(paceHistoryDays) * 86_400)
        let range = start...context.today
        async let activities = context.stores.activityStore.activities(in: range)
        async let plans = context.stores.activePlannedActivities(in: range)
        async let workouts = context.stores.workoutStore.workouts()
        return try await PaceHistory(
            activities: activities, plans: plans, workouts: workouts, athlete: context.athlete,
            gapThresholdSeconds: StatisticsCalculator().gapThresholdSeconds)
    }

    /// The planned-load estimator refined with every completed plan's actual load.
    static func estimator(_ context: ToolContext) async throws -> LinkedActivityRefinedEstimator {
        let completed = try await context.stores.planStore.plans(in: Date.distantPast...Date.distantFuture)
            .filter { $0.completedActivityID != nil }
        guard !completed.isEmpty else { return LinkedActivityRefinedEstimator(references: []) }
        async let activities = context.stores.activityStore.activities(ids: completed.compactMap(\.completedActivityID))
        async let workouts = context.stores.workoutStore.workouts()
        return try await LinkedActivityRefinedEstimator(
            plans: completed, workouts: workouts, activities: activities, calculators: StatisticsCalculator().calculators,
            athlete: context.athlete)
    }
}

/// What one planned session is expected to amount to.
public struct SessionEstimate: Codable, Sendable, Equatable {
    /// The expected distance; left out for strength sessions, without heart-rate zones, and for a sport other than
    /// running that only the pace table (a running one) could forecast.
    public var distanceMeters: Double?
    /// The distance on a slower and on a faster day; left out when too few past workouts say.
    public var distanceMinMeters: Double?
    public var distanceMaxMeters: Double?
    /// The expected duration, open and distance steps included.
    public var durationSeconds: Double
    /// The duration on a fast and on a slow day; left out when it doesn't depend on the pace.
    public var durationMinSeconds: Double?
    public var durationMaxSeconds: Double?
    /// Expected training load in TRIMP units; the hand-set load of the planned workout when there is one.
    public var load: Double
    /// `past_workouts` when the paces come from the athlete's earlier workouts, else `pace_table`.
    public var basis: String
    /// How many earlier workouts the forecast came from.
    public var basedOnActivities: Int
}

/// Builds ``SessionEstimate``s; made once per tool call, since reading the history is the expensive part.
struct SessionEstimator {
    let paceHistory: PaceHistory
    let estimator: LinkedActivityRefinedEstimator
    let athlete: AthleteProfile

    init(_ context: ToolContext) async throws {
        paceHistory = try await ToolForecast.paceHistory(context)
        estimator = try await ToolForecast.estimator(context)
        athlete = context.athlete
    }

    /// The estimate of `workout` planned on `date`, from what was known before that day.
    func estimate(_ workout: StructuredWorkout, on date: Date, loadOverride: Double? = nil, excluding activityID: UUID? = nil)
        -> SessionEstimate
    {
        let projection = StatisticsCalculator().projection(
            for: workout, athlete: athlete, paceHistory: paceHistory, before: date, excluding: activityID)
        let load = loadOverride ?? estimator.excludingReferences(onOrAfter: date).estimatedLoad(for: workout, athlete: athlete).value
        // The pace table holds running paces: it says nothing about a ride or a swim, or the distance of strength work.
        let hasDistance: Bool
        switch workout.sport {
        case .running: hasDistance = true
        case .strength, .coreStrengthTraining: hasDistance = false
        case .cycling, .swimming, .walking, .rowing, .hiking, .other: hasDistance = projection.matchedActivityCount > 0
        }
        func whole(_ value: Double) -> Double { value.rounded() }
        // A session of timed steps takes the same time on a slow and a fast day: no range then.
        let durations = projection.durationRange.flatMap { whole($0.lowerBound) < whole($0.upperBound) ? $0 : nil }
        return SessionEstimate(
            distanceMeters: hasDistance ? projection.distanceMeters.map(whole) : nil,
            distanceMinMeters: hasDistance ? projection.distanceRangeMeters.map { whole($0.lowerBound) } : nil,
            distanceMaxMeters: hasDistance ? projection.distanceRangeMeters.map { whole($0.upperBound) } : nil,
            durationSeconds: whole(projection.duration),
            durationMinSeconds: durations.map { whole($0.lowerBound) },
            durationMaxSeconds: durations.map { whole($0.upperBound) },
            load: (load * 10).rounded() / 10,
            basis: projection.matchedActivityCount > 0 ? "past_workouts" : "pace_table",
            basedOnActivities: projection.matchedActivityCount)
    }
}
