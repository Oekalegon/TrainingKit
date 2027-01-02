import Foundation
import TrainingCore

/// `list_planned_activities`: the active plan's planned workouts in a range, with the workout each one is.
public struct ListPlannedActivitiesTool: TrainingTool {
    /// The range.
    public struct Input: ToolInput {
        /// The first day, `yyyy-MM-dd`, in the athlete's time zone.
        public var from: String
        /// The last day, `yyyy-MM-dd`, included.
        public var to: String
        /// The most planned workouts to return, at most 100; 60 when left out.
        public var limit: Int?
        /// How many to skip: the `nextOffset` of the page before.
        public var offset: Int?

        public init(from: String, to: String, limit: Int? = nil, offset: Int? = nil) {
            self.from = from
            self.to = to
            self.limit = limit
            self.offset = offset
        }

        public static let example = Input(from: "2026-12-21", to: "2027-01-17", limit: 100, offset: 0)
    }

    /// One planned workout.
    public struct Item: Codable, Sendable, Equatable {
        public var id: UUID
        /// The day it is planned for, `yyyy-MM-dd`.
        public var date: String
        public var workoutID: UUID
        /// The workout's name, `nil` when the workout is no longer in the library.
        public var workoutName: String?
        public var sport: String?
        /// Why the workout is done, for example `general`, `max_hr_test`; and the session type (`easy`, `long`, ...) when set.
        public var purpose: String?
        public var sessionType: String?
        /// A load the athlete set by hand, in TRIMP units.
        public var expectedLoadOverride: Double?
        /// Whether an activity has completed it.
        public var isCompleted: Bool
        public var cycleID: UUID?
        public var planID: UUID?
        /// Instructions or reasoning for this day.
        public var notes: String?
        /// The course it is run on: its own, else its test's default, else that of a race that day.
        public var courseID: UUID?
        public var courseName: String?
        /// The timed part of a performance test: its own, else its test's default.
        public var testSegmentID: UUID?
        public var testSegmentName: String?
        /// The expected distance, duration and load; `nil` when the workout is no longer in the library.
        public var estimate: SessionEstimate?
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        public var from: String
        public var to: String
        public var planned: [Item]
        /// How many matched in all.
        public var matched: Int
        /// Whether later ones remain after these.
        public var truncated: Bool
        /// The `offset` for the next page; `nil` on the last.
        public var nextOffset: Int?
    }

    public static let name = "list_planned_activities"
    public static let description = """
        The planned workouts of the active plan in a date range, oldest first: the day, the workout (name, sport, purpose, session \
        type), a hand-set load if any, its notes, its course and test segment, whether it has been completed, and an estimate of distance, duration and load \
        (with a range, forecast from the athlete's earlier workouts at today's fitness; basis says when only the pace table was available). For the steps of a workout, get_workout. \
        A long list comes in pages: pass nextOffset as offset.
        """
    public static let isMutating = false

    /// The most items returned.
    public static let maximumItems = 100
    /// The items in a page when no limit is given: with their estimates and notes, 100 can pass the result's size limit.
    public static let defaultItems = 60

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let zone = context.athlete.timeZone
        let range = try ToolDay.range(from: input.from, to: input.to, in: zone)
        async let plans = context.stores.activePlannedActivities(in: range)
        async let library = context.stores.workoutStore.workouts()
        let workouts = Dictionary(try await library.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let found = try await plans.sorted { ($0.date, $0.id.uuidString) < ($1.date, $1.id.uuidString) }
        let page = ToolPage(found, offset: input.offset, limit: input.limit, default: Self.defaultItems, maximum: Self.maximumItems)
        let estimator = try await SessionEstimator(context)
        let courses = try await ToolCourses.Resolver(context, in: range)
        let items = page.items.map { plan -> Item in
            let workout = workouts[plan.workoutID]
            let course = courses.course(of: plan, workout: workout)
            let segment = courses.segment(of: plan, workout: workout)
            return Item(
                id: plan.id, date: ToolDay.string(plan.date, in: zone), workoutID: plan.workoutID, workoutName: workout?.name,
                sport: workout.map { ToolSport.name($0.sport) }, purpose: workout.map { ToolNames.snake($0.purpose) },
                sessionType: workout?.sessionType.map { ToolNames.snake($0) }, expectedLoadOverride: plan.expectedLoadOverride,
                isCompleted: plan.completedActivityID != nil, cycleID: plan.cycleID, planID: plan.planID,
                notes: plan.notes, courseID: course?.id, courseName: course?.name, testSegmentID: segment?.id,
                testSegmentName: segment?.name,
                estimate: workout.map {
                    estimator.estimate($0, on: plan.date, loadOverride: plan.expectedLoadOverride, excluding: plan.completedActivityID)
                })
        }
        return Output(from: input.from, to: input.to, planned: items, matched: found.count,
            truncated: page.nextOffset != nil, nextOffset: page.nextOffset)
    }
}
