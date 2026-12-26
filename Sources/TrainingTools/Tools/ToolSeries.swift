import Foundation
import TrainingCore

/// The fitness series the read tools share, built from the committed stores the way the planner builds it.
enum ToolSeries {
    /// How far past the later of the range end and today plans and races are read, in days.
    static let planHorizonDays = 180

    /// The last moment plans and races are read to, for a range ending at `end`.
    static func horizon(after end: Date, today: Date) -> Date {
        max(end, today).addingTimeInterval(Double(planHorizonDays) * 86_400)
    }

    /// The series from a year before `range` to 180 days past the later of its end and today, from the active plan.
    ///
    /// A year of history warms the averages up. Days after today are projections from the plan. The series only reaches
    /// the last day with an activity or a plan.
    ///
    /// - Parameters:
    ///   - range: The days the caller is interested in.
    ///   - context: Supplies the stores, the athlete and today.
    /// - Throws: Whatever the stores throw.
    static func metrics(through range: ClosedRange<Date>, context: ToolContext) async throws -> [FitnessMetrics] {
        let history = range.lowerBound.addingTimeInterval(-365 * 86_400)
        let horizon = horizon(after: range.upperBound, today: context.today)
        async let activities = context.stores.activityStore.activities(in: history...range.upperBound)
        async let plans = context.stores.activePlannedActivities(in: history...horizon)
        async let workouts = context.stores.workoutStore.workouts()
        // The lower bound can't be today when the range lies in the past: a closed range must not run backwards.
        async let races = context.stores.raceStore.races(in: min(context.today, range.lowerBound)...horizon)
        return try await DefaultSeriesEngine(estimator: ToolForecast.estimator(context)).metrics(
            activities: activities, plans: plans, workouts: workouts, races: races, athlete: context.athlete, today: context.today)
    }
}
