import Foundation
import TrainingCore

/// `list_workouts`: the workout library, which planned activities point to.
public struct ListWorkoutsTool: TrainingTool {
    /// The optional filter.
    public struct Input: ToolInput {
        /// Only this sport, for example `running`; every sport when absent.
        public var sport: String?

        public init(sport: String? = nil) { self.sport = sport }

        public static let example = Input(sport: "running")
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
        public var truncated: Bool
    }

    public static let name = "list_workouts"
    public static let description = """
        The workouts in the library (name, sport, purpose, session type, long run or not) that planned activities refer to by id. \
        Not the step-by-step structure.
        """
    public static let isMutating = false

    /// The most workouts returned.
    public static let maximumItems = 300

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        var sport: Sport?
        if let text = input.sport {
            guard let named = ToolSport.sport(named: text) else { throw ListActivitiesTool.UnknownSport(text: text) }
            sport = named
        }
        let found = try await context.stores.workoutStore.workouts()
            .filter { workout in sport.map { workout.sport == $0 } ?? true }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let items = found.prefix(Self.maximumItems).map {
            Item(
                id: $0.id, name: $0.name, sport: ToolSport.name($0.sport), purpose: ToolNames.snake($0.purpose),
                sessionType: $0.sessionType.map { ToolNames.snake($0) }, isLongRun: $0.isLongRun, blockCount: $0.blocks.count)
        }
        return Output(workouts: Array(items), truncated: found.count > Self.maximumItems)
    }
}
