import Foundation
import TrainingCore

/// `get_period_stats`: totals over a date range (a week, a cycle, a season), by sport, from the same calculator the app shows.
///
/// Past days count what was done; days after today count what is planned, and the result says so. Missed plans never count.
public struct GetPeriodStatsTool: TrainingTool {
    /// The range.
    public struct Input: ToolInput {
        /// The first day, `yyyy-MM-dd`, in the athlete's time zone.
        public var from: String
        /// The last day, `yyyy-MM-dd`, included.
        public var to: String

        public init(from: String, to: String) {
            self.from = from
            self.to = to
        }

        public static let example = Input(from: "2026-12-14", to: "2026-12-20")
    }

    /// Totals for one sport.
    public struct SportTotals: Codable, Sendable, Equatable {
        public var sport: String
        /// The total distance in meters.
        public var distanceMeters: Double
        /// The total duration in seconds.
        public var durationSeconds: Double
        /// Training load in TRIMP units.
        public var load: Double
        /// How many activities, or planned workouts after today.
        public var activityCount: Int
        /// Seconds in each heart-rate zone, zone 1 first; empty without heart rate.
        public var secondsInHeartRateZone: [Double]
        /// The furthest single activity in this sport, in meters; `nil` when none has a distance.
        public var longestActivityDistanceMeters: Double?
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        public var from: String
        public var to: String
        /// Whether some of it is planned rather than done (the range reaches past today).
        public var includesPlanned: Bool
        /// How many activities (and planned workouts, for days after today) the range holds.
        public var activityCount: Int
        /// The total distance in meters; planned distance is estimated from earlier workouts.
        public var distanceMeters: Double
        /// The total duration in seconds.
        public var durationSeconds: Double
        /// The total training load in TRIMP units.
        public var load: Double
        /// The longest single activity, in seconds.
        public var longestActivitySeconds: Double
        /// The furthest single activity of any sport, in meters; `nil` when none has a distance.
        public var longestActivityDistanceMeters: Double?
        /// Seconds in each heart-rate zone, zone 1 first; empty without heart rate.
        public var secondsInHeartRateZone: [Double]
        /// The share of heart-rate time in zones 1 and 2 against zones 3 to 5, as fractions, when there is any heart-rate time.
        public var easyShare: Double?
        /// The same totals for each sport, sorted by sport name.
        public var bySport: [SportTotals]
        public var notes: [String]
    }

    public static let name = "get_period_stats"
    public static let description = """
        Totals over a date range, such as a week, a cycle or a season: distance, duration, training load, activity count, longest \
        activity by time and by distance (per sport too), time in heart-rate zones and the same by sport. Past days count what was \
        done, days after today what is planned (includesPlanned says which). Use it, not your own sums.
        """
    public static let isMutating = false

    /// The longest range, in days.
    public static let maximumDays = 731

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let zone = context.athlete.timeZone
        let range = try ToolDay.range(from: input.from, to: input.to, in: zone)
        let days = Int(range.upperBound.timeIntervalSince(range.lowerBound) / 86_400) + 1
        guard days <= Self.maximumDays else { throw GetFitnessMetricsTool.RangeTooLong(days: days, maximum: Self.maximumDays) }
        async let activities = context.stores.activityStore.activities(in: range)
        async let plans = context.stores.activePlannedActivities(in: range)
        async let workouts = context.stores.workoutStore.workouts()
        async let races = context.stores.raceStore.races(in: range)
        let stats = try await StatisticsCalculator(estimator: ToolForecast.estimator(context)).periodStats(
            activities: activities, plans: plans, workouts: workouts, races: races, athlete: context.athlete, range: range,
            asOf: context.today, previous: nil, paceHistory: ToolForecast.paceHistory(context))
        let zones = Self.zoneSeconds(stats.timeInZone)
        let easy = zones.count >= 5 && zones.reduce(0, +) > 0 ? (zones[0] + zones[1]) / zones.reduce(0, +) : nil
        let sports = stats.bySport.values
            .sorted { ToolSport.name($0.sport) < ToolSport.name($1.sport) }
            .map {
                SportTotals(
                    sport: ToolSport.name($0.sport), distanceMeters: $0.distanceMeters, durationSeconds: $0.time, load: $0.load,
                    activityCount: $0.activityCount, secondsInHeartRateZone: Self.zoneSeconds($0.timeInZone),
                    longestActivityDistanceMeters: $0.longestActivityDistanceMeters)
            }
        var notes = [
            "Load is TRIMP. Plans before today that were not done are missed and never counted.",
            "Planned distance, duration and load are forecast from earlier workouts, at today's fitness: no gain over the plan is assumed.",
        ]
        if stats.isProjected { notes.append("The range reaches past today, so part of these totals is planned.") }
        return Output(
            from: input.from, to: input.to, includesPlanned: stats.isProjected, activityCount: stats.activityCount,
            distanceMeters: stats.totalDistanceMeters, durationSeconds: stats.totalTime, load: stats.totalLoad,
            longestActivitySeconds: stats.longestActivityTime, longestActivityDistanceMeters: stats.longestActivityDistanceMeters,
            secondsInHeartRateZone: zones, easyShare: easy, bySport: sports, notes: notes)
    }

    static func zoneSeconds(_ time: TimeInZone) -> [Double] { ListActivitiesTool.zoneSeconds(time) }
}
