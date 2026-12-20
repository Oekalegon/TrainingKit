import Foundation
import TrainingCore

/// `list_activities`: completed activities as summaries, newest first, never their raw samples.
public struct ListActivitiesTool: TrainingTool {
    /// The range and the filters.
    public struct Input: ToolInput {
        /// The first day, `yyyy-MM-dd`, in the athlete's time zone.
        public var from: String
        /// The last day, `yyyy-MM-dd`, included (a day ends at midnight in the athlete's time zone).
        public var to: String
        /// Only this sport, for example `running`; every sport when absent.
        public var sport: String?
        /// The most activities to return, 50 by default and at most 200.
        public var limit: Int?

        public init(from: String, to: String, sport: String? = nil, limit: Int? = nil) {
            self.from = from
            self.to = to
            self.sport = sport
            self.limit = limit
        }

        public static let example = Input(from: "2026-11-01", to: "2026-11-30", sport: "running", limit: 50)
    }

    /// One activity.
    public struct Item: Codable, Sendable, Equatable {
        public var id: UUID
        /// The day it started, `yyyy-MM-dd`.
        public var date: String
        public var sport: String
        public var title: String?
        public var durationSeconds: Double
        public var distanceMeters: Double?
        public var averageHeartRateBPM: Double?
        /// The activity's training load, in TRIMP units.
        public var load: Double
        /// How the load was worked out, for example from heart rate or from perceived effort.
        public var loadMethod: String
        /// Seconds in each heart-rate zone, zone 1 first; empty without heart rate.
        public var secondsInHeartRateZone: [Double]
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        public var from: String
        public var to: String
        public var activities: [Item]
        /// How many activities matched in all.
        public var matched: Int
        /// Whether `activities` leaves out some that matched (the newest are kept).
        public var truncated: Bool
    }

    public static let name = "list_activities"
    public static let description = """
        Completed activities in a date range as summaries (date, sport, duration, distance, average heart rate, training load, time \
        in heart-rate zones), newest first. No raw samples. Use get_fitness_metrics for load over time, not a sum of these.
        """
    public static let isMutating = false

    /// The default and the largest number of activities returned.
    public static let defaultLimit = 50
    public static let maximumLimit = 200

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let zone = context.athlete.timeZone
        let range = try ToolDay.range(from: input.from, to: input.to, in: zone)
        var sport: Sport?
        if let text = input.sport {
            guard let named = ToolSport.sport(named: text) else { throw UnknownSport(text: text) }
            sport = named
        }
        let limit = min(max(input.limit ?? Self.defaultLimit, 1), Self.maximumLimit)
        let found = try await context.stores.activityStore.activities(in: range)
            .filter { activity in sport.map { activity.sport == $0 } ?? true }
            .sorted { $0.start > $1.start }
        let calculator = StatisticsCalculator()
        let items = found.prefix(limit).map { activity -> Item in
            let summary = calculator.summary(for: activity, athlete: context.athlete)
            return Item(
                id: activity.id, date: ToolDay.string(activity.start, in: zone), sport: ToolSport.name(activity.sport),
                title: activity.title, durationSeconds: summary.movingTime, distanceMeters: summary.distanceMeters,
                averageHeartRateBPM: summary.averageHeartRateBPM, load: summary.load.value,
                loadMethod: ToolNames.loadMethod(summary.load.method), secondsInHeartRateZone: Self.zoneSeconds(summary.timeInZone))
        }
        return Output(from: input.from, to: input.to, activities: Array(items), matched: found.count, truncated: found.count > limit)
    }

    private static func zoneSeconds(_ time: TimeInZone) -> [Double] {
        guard time.total > 0 else { return [] }
        return (1...max(5, time.seconds.keys.max() ?? 0)).map { time.seconds[$0] ?? 0 }
    }

    /// The tool-facing error for a sport name that is none we know.
    struct UnknownSport: Error, LocalizedError, Equatable {
        let text: String
        var errorDescription: String? {
            "'\(text)' is not a sport. Use running, cycling, swimming, strength, core_strength, walking, rowing or hiking."
        }
    }
}
