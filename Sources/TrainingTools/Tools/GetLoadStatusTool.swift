import Foundation
import TrainingCore

/// `get_load_status`: where the athlete stands on one day: fitness, fatigue, form, how fast fitness is changing and how hard the
/// last weeks were, all worked out by the series engine so a model never adds loads itself.
public struct GetLoadStatusTool: TrainingTool {
    /// The day.
    public struct Input: ToolInput {
        /// The day, `yyyy-MM-dd`; today when absent. A day after today is a projection from the plan.
        public var day: String?

        public init(day: String? = nil) { self.day = day }

        public static let example = Input(day: "2026-12-20")
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        public var day: String
        /// Chronic training load at the end of the day (fitness).
        public var ctl: Double
        /// Acute training load at the end of the day (fatigue).
        public var atl: Double
        /// Form on the morning of the day: the previous day's CTL minus its ATL.
        public var tsb: Double
        /// Acute to chronic ratio, ATL over CTL; `nil` when CTL is zero.
        public var acuteChronicRatio: Double?
        /// How much CTL rose per week over the 7 days up to the day; `nil` when the series has no row 7 days earlier.
        public var rampPerWeek7Day: Double?
        /// The same over 28 days, as the average rise per week.
        public var rampPerWeek28Day: Double?
        /// Training load of the 7 days up to and including the day, in TRIMP units.
        public var load7Day: Double
        /// Training load of the 28 days up to and including the day.
        public var load28Day: Double
        /// How many days the 7- and 28-day totals cover; fewer than the window means the series starts inside it.
        public var daysIn7DayWindow: Int
        public var daysIn28DayWindow: Int
        public var monotony: Double?
        public var strain: Double?
        /// Whether the day or any day of the 28-day window is projected from the plan.
        public var isProjected: Bool
        /// Whether the day or any day of the 28-day window is still warming up.
        public var isWarmingUp: Bool
        public var definitions: [String]
        public var notes: [String]
    }

    public static let name = "get_load_status"
    public static let description = """
        The athlete's load state on one day: CTL (fitness), ATL (fatigue), TSB (form), acute:chronic ratio, CTL ramp per week over 7 \
        and 28 days, load of the last 7 and 28 days, monotony and strain. Computed in code from the same series as the planner. Use \
        it instead of working these out yourself; use get_fitness_metrics for a series.
        """
    public static let isMutating = false

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let zone = context.athlete.timeZone
        let label = input.day ?? ToolDay.string(context.today, in: zone)
        let day = try ToolDay.range(from: label, to: label, in: zone)  // one day: `lowerBound` is its start
        let series = try await ToolSeries.metrics(through: day, context: context)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        func row(_ offset: Int) -> FitnessMetrics? {
            guard let date = calendar.date(byAdding: .day, value: offset, to: day.lowerBound) else { return nil }
            return series.first { calendar.isDate($0.day, inSameDayAs: date) }
        }
        guard let today = row(0) else { throw NoData(day: label) }
        func ramp(_ days: Int) -> Double? { row(-days).map { (today.ctl - $0.ctl) / Double(days) * 7 } }
        func window(_ days: Int) -> [FitnessMetrics] { (-(days - 1)...0).compactMap(row) }
        let week = window(7), month = window(28)
        var notes: [String] = []
        if today.isProjected { notes.append("This day is after today, so every figure is a projection from the active plan.") }
        let all = month
        if all.contains(where: \.isProjected) && !today.isProjected {
            notes.append("Part of the 28-day window is projected from the plan, not measured.")
        }
        if week.count < 7 || month.count < 28 {
            notes.append("The series starts after the window does, so the load totals cover \(week.count) of 7 and \(month.count) of 28 days.")
        }
        if today.isWarmingUp || all.contains(where: \.isWarmingUp) { notes.append("The averages are still warming up (the first 42 days of history) within the window; do not trust them.") }
        return Output(
            day: label, ctl: today.ctl, atl: today.atl, tsb: today.tsb, acuteChronicRatio: today.ctl > 0 ? today.atl / today.ctl : nil,
            rampPerWeek7Day: ramp(7), rampPerWeek28Day: ramp(28), load7Day: week.reduce(0) { $0 + $1.load }, load28Day: month.reduce(0) { $0 + $1.load },
            daysIn7DayWindow: week.count, daysIn28DayWindow: month.count,
            monotony: today.monotony.isFinite ? today.monotony : nil, strain: today.strain.isFinite ? today.strain : nil,
            isProjected: today.isProjected || all.contains(where: \.isProjected),
            isWarmingUp: today.isWarmingUp || all.contains(where: \.isWarmingUp),
            definitions: [
                "CTL (fitness) is a 42-day exponentially weighted average of daily TRIMP; ATL (fatigue) a 7-day one.",
                "TSB (form) is the previous day's CTL minus its ATL; negative means tired.",
                "Ramp is the rise in CTL per week: (CTL on the day minus CTL N days earlier) over N days, times 7.",
                "Acute:chronic ratio is ATL over CTL.",
                "Load over 7 or 28 days is the sum of the daily TRIMP of the days up to and including the day.",
            ],
            notes: notes)
    }

    /// The tool-facing error for a day the series does not reach.
    struct NoData: Error, LocalizedError, Equatable {
        let day: String
        var errorDescription: String? {
            "The series has no row for \(day): it starts at the first activity and ends at the last activity or plan."
        }
    }
}
