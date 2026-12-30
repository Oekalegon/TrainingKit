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
        /// The most races to return, at most 100, which is also the default.
        public var limit: Int?
        /// How many to skip: the `nextOffset` of the page before.
        public var offset: Int?

        public init(from: String, to: String, limit: Int? = nil, offset: Int? = nil) {
            self.from = from
            self.to = to
            self.limit = limit
            self.offset = offset
        }

        public static let example = Input(from: "2026-12-21", to: "2027-06-30", limit: 100, offset: 0)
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
        /// The race's course, an id from `list_courses`; `nil` for none.
        public var courseID: UUID?
        /// The course's name, when the host keeps courses.
        public var courseName: String?
        /// The race-day target; `nil` for none.
        public var target: ToolRaceTarget?
        /// Whether it is a trail or mountain race rather than a road race.
        public var isTrail: Bool
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        public var from: String
        public var to: String
        public var races: [Item]
        /// How many matched in all.
        public var matched: Int
        /// Whether later ones remain after these.
        public var truncated: Bool
        /// The `offset` for the next page; `nil` on the last.
        public var nextOffset: Int?
    }

    public static let name = "list_races"
    public static let description = "Races in a date range, oldest first: name, day, priority (primary, secondary, tertiary), distance, course, race-day target, hand-set load and whether it is a trail race, a page at a time."
    public static let isMutating = false

    /// The most races returned.
    public static let maximumItems = 100

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let zone = context.athlete.timeZone
        let range = try ToolDay.range(from: input.from, to: input.to, in: zone)
        let found = try await context.stores.raceStore.races(in: range)
            .sorted { ($0.date, $0.id.uuidString) < ($1.date, $1.id.uuidString) }
        let page = ToolPage(found, offset: input.offset, limit: input.limit, default: Self.maximumItems, maximum: Self.maximumItems)
        let courseNames = try await RaceSupport.courseNames(context)
        let items = page.items.map { RaceSupport.item($0, courseNames: courseNames, in: zone) }
        return Output(from: input.from, to: input.to, races: items, matched: found.count,
            truncated: page.nextOffset != nil, nextOffset: page.nextOffset)
    }
}
