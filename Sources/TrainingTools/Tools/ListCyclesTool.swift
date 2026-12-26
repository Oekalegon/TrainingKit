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
        /// The most cycles to return, at most 100, which is also the default.
        public var limit: Int?
        /// How many to skip: the `nextOffset` of the page before.
        public var offset: Int?

        public init(from: String, to: String, limit: Int? = nil, offset: Int? = nil) {
            self.from = from
            self.to = to
            self.limit = limit
            self.offset = offset
        }

        public static let example = Input(from: "2026-12-21", to: "2027-03-31", limit: 100, offset: 0)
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
        /// Why the cycle is shaped as it is.
        public var notes: String?
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        public var from: String
        public var to: String
        public var cycles: [Item]
        /// How many matched in all.
        public var matched: Int
        /// Whether later ones remain after these.
        public var truncated: Bool
        /// The `offset` for the next page; `nil` on the last.
        public var nextOffset: Int?
    }

    public static let name = "list_cycles"
    public static let description = """
        The training cycles (macro, meso, micro) of the active plan that overlap a date range: level, phase, load role of a micro, \
        dates, the cycle each sits in, the race it builds to and its notes on why it is shaped that way. For totals and fitness of a cycle, call get_cycle_stats with its id. \
        A long list comes in pages: pass nextOffset as offset.
        """
    public static let isMutating = false

    /// The most cycles returned.
    public static let maximumItems = 100

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let zone = context.athlete.timeZone
        let range = try ToolDay.range(from: input.from, to: input.to, in: zone)
        let found = try await context.stores.activeCycles(in: range)
            .sorted {
                ($0.dateRange.lowerBound, $0.dateRange.upperBound, $0.id.uuidString)
                    < ($1.dateRange.lowerBound, $1.dateRange.upperBound, $1.id.uuidString)
            }
        let page = ToolPage(found, offset: input.offset, limit: input.limit, default: Self.maximumItems, maximum: Self.maximumItems)
        let items = page.items.map {
            Item(
                id: $0.id, level: ToolNames.snake($0.level), phase: $0.phase.id, loadRole: $0.loadRole.map { ToolNames.snake($0) },
                name: $0.name, from: ToolDay.string($0.dateRange.lowerBound, in: zone), to: ToolDay.string($0.dateRange.upperBound, in: zone),
                parentID: $0.parentID, targetRaceID: $0.targetRaceID, planID: $0.planID,
                notes: $0.notes)
        }
        return Output(from: input.from, to: input.to, cycles: items, matched: found.count,
            truncated: page.nextOffset != nil, nextOffset: page.nextOffset)
    }
}
