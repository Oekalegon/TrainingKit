import Foundation
import TrainingCore

/// `list_races`: the races in a range, with their priority.
public struct ListRacesTool: TrainingTool {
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

        public static let example = Input(from: "2026-12-21", to: "2027-06-30")
    }

    /// One race.
    public struct Item: Codable, Sendable, Equatable {
        public var id: UUID
        public var name: String
        /// The race day, `yyyy-MM-dd`.
        public var date: String
        /// `primary`, `secondary` or `tertiary`: how much the season is built around it.
        public var priority: String
        public var distanceMeters: Double
        /// A load the athlete set by hand, in TRIMP units.
        public var expectedLoadOverride: Double?
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        public var from: String
        public var to: String
        public var races: [Item]
        /// Whether `races` leaves out some that matched (the earliest are kept).
        public var truncated: Bool
    }

    public static let name = "list_races"
    public static let description = "Races in a date range, oldest first: name, day, priority (primary, secondary, tertiary) and distance."
    public static let isMutating = false

    /// The most races returned.
    public static let maximumItems = 300

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let zone = context.athlete.timeZone
        let range = try ToolDay.range(from: input.from, to: input.to, in: zone)
        let found = try await context.stores.raceStore.races(in: range).sorted { $0.date < $1.date }
        let items = found.prefix(Self.maximumItems).map {
            Item(
                id: $0.id, name: $0.name, date: ToolDay.string($0.date, in: zone), priority: ToolNames.snake($0.priority),
                distanceMeters: $0.distanceMeters, expectedLoadOverride: $0.expectedLoadOverride)
        }
        return Output(from: input.from, to: input.to, races: Array(items), truncated: found.count > Self.maximumItems)
    }
}
