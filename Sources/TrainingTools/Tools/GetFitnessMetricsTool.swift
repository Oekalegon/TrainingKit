import Foundation
import TrainingCore

/// `get_fitness_metrics`: the training-load and fitness series (load, CTL, ATL, TSB), by day or by week.
///
/// Computed by ``DefaultSeriesEngine``, the same series the planner and the sandbox use, from a year of history before the
/// range so the averages are warmed up. Days after today are projections from the plan.
public struct GetFitnessMetricsTool: TrainingTool {
    /// The range and the resolution.
    public struct Input: ToolInput {
        /// The first day, `yyyy-MM-dd`.
        public var from: String
        /// The last day, `yyyy-MM-dd`, included.
        public var to: String
        /// `daily` or `weekly`; weekly by default for a range over 60 days, daily otherwise.
        public var resolution: String?

        public init(from: String, to: String, resolution: String? = nil) {
            self.from = from
            self.to = to
            self.resolution = resolution
        }

        public static let example = Input(from: "2026-09-01", to: "2026-12-20", resolution: "weekly")
    }

    /// One day, or one week.
    public struct Row: Codable, Sendable, Equatable {
        /// The day, or the first day of the week, `yyyy-MM-dd`.
        public var day: String
        /// Training load in TRIMP units: the day's, or the week's total.
        public var load: Double
        /// Chronic training load at the end of the day or week (fitness).
        public var ctl: Double
        /// Acute training load at the end of the day or week (fatigue).
        public var atl: Double
        /// Training stress balance at the end of the day or week (form).
        public var tsb: Double
        /// Mean load over standard deviation of the last week; `nil` when it is undefined, for example in a week of rest.
        public var monotony: Double?
        public var strain: Double?
        /// Whether any part is projected from the plan rather than measured.
        public var isProjected: Bool
        /// Whether the averages are still warming up and should not be trusted.
        public var isWarmingUp: Bool
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        public var from: String
        public var to: String
        public var resolution: String
        public var rows: [Row]
        /// The definitions behind the numbers.
        public var definitions: [String]
    }

    public static let name = "get_fitness_metrics"
    public static let description = """
        Training load and fitness over a date range, by day or week: load (TRIMP), CTL (fitness), ATL (fatigue), TSB (form), \
        monotony and strain. Days after today are projections from the plan and are marked. Always use these numbers rather \
        than adding activity loads yourself.
        """
    public static let isMutating = false

    /// The longest range returned: two years, so a result stays a size a model can read.
    public static let maximumDays = 731

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let zone = context.athlete.timeZone
        let range = try ToolDay.range(from: input.from, to: input.to, in: zone)
        let days = Int(range.upperBound.timeIntervalSince(range.lowerBound) / 86_400) + 1
        guard days <= Self.maximumDays else { throw RangeTooLong(days: days, maximum: Self.maximumDays) }
        let weekly: Bool
        switch input.resolution?.lowercased() {
        case nil: weekly = days > 60
        case "daily": weekly = false
        case "weekly": weekly = true
        case .some(let other): throw UnknownResolution(text: other)
        }

        let history = range.lowerBound.addingTimeInterval(-365 * 86_400)
        async let activities = context.stores.activityStore.activities(in: history...range.upperBound)
        async let plans = context.stores.activePlannedActivities(in: history...range.upperBound.addingTimeInterval(180 * 86_400))
        async let workouts = context.stores.workoutStore.workouts()
        async let races = context.stores.raceStore.races(in: context.today...range.upperBound.addingTimeInterval(180 * 86_400))
        let series = try await DefaultSeriesEngine().metrics(
            activities: activities, plans: plans, workouts: workouts, races: races, athlete: context.athlete, today: context.today)
        let inRange = series.filter { range.contains($0.day) }

        let rows = weekly ? Self.weekly(inRange, athlete: context.athlete) : inRange.map { Self.row($0, in: zone) }
        return Output(
            from: input.from, to: input.to, resolution: weekly ? "weekly" : "daily", rows: rows,
            definitions: [
                "Load is TRIMP (heart-rate based training impulse); a week's load is the sum of its days.",
                "CTL is a 42-day exponentially weighted average of daily load (fitness); ATL a 7-day one (fatigue).",
                "TSB is the previous day's CTL minus ATL (form): negative when tired, positive when fresh.",
                "Monotony is the mean over the standard deviation of the last 7 days' load, strain the week's load times it.",
                "Weekly rows give the week's load and the CTL, ATL and TSB at its last day.",
                "The series starts on the day of the athlete's first activity, so earlier days have no row.",
                "Days after today are projected from the plan (isProjected); the first 42 days of history are warm-up (isWarmingUp).",
            ])
    }

    private static func finite(_ value: Double) -> Double? { value.isFinite ? value : nil }

    private static func row(_ metrics: FitnessMetrics, in zone: TimeZone) -> Row {
        Row(
            day: ToolDay.string(metrics.day, in: zone), load: metrics.load, ctl: metrics.ctl, atl: metrics.atl, tsb: metrics.tsb,
            monotony: finite(metrics.monotony), strain: finite(metrics.strain), isProjected: metrics.isProjected,
            isWarmingUp: metrics.isWarmingUp)
    }

    private static func weekly(_ days: [FitnessMetrics], athlete: AthleteProfile) -> [Row] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = athlete.timeZone
        calendar.firstWeekday = athlete.weekStartsOn.rawValue
        let weeks = Dictionary(grouping: days) { calendar.dateInterval(of: .weekOfYear, for: $0.day)?.start ?? $0.day }
        return weeks.keys.sorted().compactMap { start in
            guard let week = weeks[start]?.sorted(by: { $0.day < $1.day }), let last = week.last else { return nil }
            return Row(
                day: ToolDay.string(start, in: athlete.timeZone), load: week.reduce(0) { $0 + $1.load }, ctl: last.ctl, atl: last.atl,
                tsb: last.tsb, monotony: finite(last.monotony), strain: finite(last.strain), isProjected: week.contains { $0.isProjected },
                isWarmingUp: week.contains { $0.isWarmingUp })
        }
    }

    struct RangeTooLong: Error, LocalizedError, Equatable {
        let days: Int
        let maximum: Int
        var errorDescription: String? { "That range is \(days) days; ask for at most \(maximum), or use weekly resolution over shorter spans." }
    }

    struct UnknownResolution: Error, LocalizedError, Equatable {
        let text: String
        var errorDescription: String? { "'\(text)' is not a resolution. Use daily or weekly." }
    }
}
