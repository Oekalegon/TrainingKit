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

    /// A performance test that can be planned (TRN-62).
    public struct Test: Codable, Sendable, Equatable {
        /// Pass it to `add_planned_activity` as `workoutID`.
        public var templateID: UUID
        public var name: String
        public var sport: String
        public var purpose: String
        /// The course it is run on unless the plan says otherwise; `nil` when it has none.
        public var defaultCourseID: UUID?
        public var defaultCourseName: String?
        /// The timed part of that course; `nil` when none is set.
        public var defaultTestSegmentID: UUID?
        public var defaultTestSegmentName: String?
        /// The length of the steady part and what `steadyMinutes` may set it to; `nil` for a test without one.
        public var steadyMinutes: Minutes?

        /// A length in minutes with its range.
        public struct Minutes: Codable, Sendable, Equatable {
            public var normal: Double
            public var minimum: Double?
            public var maximum: Double?
        }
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
        /// The performance tests that can be planned, on the first page; empty on later ones.
        public var tests: [Test]
    }

    public static let name = "list_workouts"
    public static let description = """
        The workouts in the library (name, sport, purpose, session type, long run or not) that planned activities refer to by id. \
        For the step-by-step structure, use get_workout. \
        A long list comes in pages: pass nextOffset as offset. \
        \(TestWorkouts.guidance)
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
            truncated: page.nextOffset != nil, nextOffset: page.nextOffset,
            tests: (input.offset ?? 0) == 0 ? try await tests(sport: sport, context: context) : [])
    }

    private func tests(sport: Sport?, context: ToolContext) async throws -> [Test] {
        let defaults = try await context.stores.courseStore?.templateCourseDefaults() ?? [:]
        let segments = try await context.stores.courseStore?.templateTestSegments() ?? [:]
        let names = defaults.isEmpty && segments.isEmpty ? [:] : try await ToolCourses.names(context)
        return try await TestWorkouts.templates(context)
            .filter { template in sport.map { template.sport == $0 } ?? true }
            .map { template in
                let steady = template.parameters.first { $0.key == "duration" }
                // A default naming a course this device doesn't have yet is left out: there is nothing to say about it.
                let course = defaults[template.id].flatMap { id in names[id].map { (id: id, name: $0) } }
                let segment = segments[template.id].flatMap { id in names[id].map { (id: id, name: $0) } }
                return Test(
                    templateID: template.id, name: template.name, sport: ToolSport.name(template.sport),
                    purpose: ToolNames.snake(template.purpose), defaultCourseID: course?.id, defaultCourseName: course?.name,
                    defaultTestSegmentID: segment?.id, defaultTestSegmentName: segment?.name,
                    steadyMinutes: steady.map {
                        Test.Minutes(
                            normal: $0.defaultValue / 60, minimum: $0.range.map { $0.lowerBound / 60 }, maximum: $0.range.map { $0.upperBound / 60 })
                    })
            }
    }
}
