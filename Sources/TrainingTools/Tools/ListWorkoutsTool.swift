import Foundation
import TrainingCore

/// `list_workouts`: the workout library, which planned activities point to.
public struct ListWorkoutsTool: TrainingTool {
    /// The optional filter.
    public struct Input: ToolInput {
        /// Only this sport, for example `running`; every sport when absent.
        public var sport: String?
        /// The most workouts to return, at most 100, which is also the default.
        public var limit: Int?
        /// How many to skip: the `nextOffset` of the page before.
        public var offset: Int?

        public init(sport: String? = nil, limit: Int? = nil, offset: Int? = nil) {
            self.sport = sport
            self.limit = limit
            self.offset = offset
        }

        public static let example = Input(sport: "running", limit: 100, offset: 0)
    }

    /// One workout.
    public struct Item: Codable, Sendable, Equatable {
        public var id: UUID
        public var name: String
        public var sport: String
        public var purpose: String
        public var sessionType: String?
        public var isLongRun: Bool
        /// How many blocks the workout has.
        public var blockCount: Int
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        public var workouts: [Item]
        /// How many workouts matched in all.
        public var matched: Int
        /// Whether more remain after these.
        public var truncated: Bool
        /// The `offset` for the next page; `nil` on the last.
        public var nextOffset: Int?
    }

    public static let name = "list_workouts"
    public static let description = """
        The workouts in the library (name, sport, purpose, session type, long run or not) that planned activities refer to by id. \
        For the step-by-step structure, use get_workout. \
        A long list comes in pages: pass nextOffset as offset.
        """
    public static let isMutating = false

    /// The most workouts returned.
    public static let maximumItems = 100

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        var sport: Sport?
        if let text = input.sport {
            guard let named = ToolSport.sport(named: text) else { throw ListActivitiesTool.UnknownSport(text: text) }
            sport = named
        }
        let found = try await context.stores.workoutStore.workouts()
            .filter { workout in sport.map { workout.sport == $0 } ?? true }
            .sorted {
                let order = $0.name.localizedCaseInsensitiveCompare($1.name)
                return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
            }
        let page = ToolPage(found, offset: input.offset, limit: input.limit, default: Self.maximumItems, maximum: Self.maximumItems)
        let items = page.items.map {
            Item(
                id: $0.id, name: $0.name, sport: ToolSport.name($0.sport), purpose: ToolNames.snake($0.purpose),
                sessionType: $0.sessionType.map { ToolNames.snake($0) }, isLongRun: $0.isLongRun, blockCount: $0.blocks.count)
        }
        return Output(workouts: items, matched: found.count,
            truncated: page.nextOffset != nil, nextOffset: page.nextOffset)
    }
}
