import Foundation
import TrainingCore

/// `list_cycles`: the macro, meso and micro cycles of the active plan that overlap a range.
public struct ListCyclesTool: TrainingTool {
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

        public static let example = Input(from: "2026-12-21", to: "2027-03-31")
    }

    /// One cycle.
    public struct Item: Codable, Sendable, Equatable {
        public var id: UUID
        /// `macro`, `meso` or `micro`.
        public var level: String
        /// The phase, for example `base`, `build`, `peak`, `taper`.
        public var phase: String
        /// For a micro: `build`, `recovery` or `taper`.
        public var loadRole: String?
        public var name: String
        /// The first and last day, `yyyy-MM-dd`, both included.
        public var from: String
        public var to: String
        /// The cycle this one sits in.
        public var parentID: UUID?
        public var targetRaceID: UUID?
        public var planID: UUID?
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        public var from: String
        public var to: String
        public var cycles: [Item]
        /// Whether `cycles` leaves out some that matched (the earliest are kept).
        public var truncated: Bool
    }

    public static let name = "list_cycles"
    public static let description = """
        The training cycles (macro, meso, micro) of the active plan that overlap a date range: level, phase, load role of a micro, \
        dates, the cycle each sits in and the race it builds to. For totals over a cycle, call get_period_stats with its dates.
        """
    public static let isMutating = false

    /// The most cycles returned.
    public static let maximumItems = 300

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let zone = context.athlete.timeZone
        let range = try ToolDay.range(from: input.from, to: input.to, in: zone)
        let found = try await context.stores.activeCycles(in: range)
            .sorted { ($0.dateRange.lowerBound, $0.dateRange.upperBound) < ($1.dateRange.lowerBound, $1.dateRange.upperBound) }
        let items = found.prefix(Self.maximumItems).map {
            Item(
                id: $0.id, level: ToolNames.snake($0.level), phase: $0.phase.id, loadRole: $0.loadRole.map { ToolNames.snake($0) },
                name: $0.name, from: ToolDay.string($0.dateRange.lowerBound, in: zone), to: ToolDay.string($0.dateRange.upperBound, in: zone),
                parentID: $0.parentID, targetRaceID: $0.targetRaceID, planID: $0.planID)
        }
        return Output(from: input.from, to: input.to, cycles: Array(items), truncated: found.count > Self.maximumItems)
    }
}
