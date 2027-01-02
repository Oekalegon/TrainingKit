import Foundation
import TrainingCore

/// What the tools share about courses and test segments (KIT-42).
enum ToolCourses {
    static let plannedGuidance = """
        courseID and testSegmentID are course ids from list_courses, or `none`, or `template` to follow the test's \
        default. The test segment is the part of the course where a performance test is timed, and only a test takes one; \
        check with get_course that the course contains it.
        """

    /// The stored course names by id.
    static func names(_ context: ToolContext) async throws -> [UUID: String] {
        let summaries = try await context.stores.courseStore?.courseSummaries() ?? []
        return Dictionary(summaries.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    static func course(_ id: UUID, _ context: ToolContext) async throws -> Course {
        guard let course = try await context.stores.courseStore?.course(id: id) else {
            throw DraftRefused("There is no course \(id.uuidString). Use list_courses.")
        }
        return course
    }

    /// A planned workout's value for `text`: `nil` follows the template, ``PlannedActivity/noCourseID`` is none.
    private static func value(_ text: String, _ context: ToolContext) async throws -> UUID? {
        switch text.lowercased() {
        case "template": return nil
        case "none": return PlannedActivity.noCourseID
        default:
            guard let id = UUID(uuidString: text) else {
                throw DraftRefused("'\(text)' is not a course id, `none` or `template`.")
            }
            return try await course(id, context).id
        }
    }

    /// Sets the course and test segment given on `plan`. As in the app, a course is refused when the plan has a test
    /// segment of its own that the course doesn't contain.
    static func apply(
        course courseText: String?, segment segmentText: String?, to plan: inout PlannedActivity, _ context: ToolContext
    ) async throws {
        if let segmentText { plan.testSegmentID = try await value(segmentText, context) }
        guard let courseText else { return }
        plan.courseID = try await value(courseText, context)
        guard let courseID = plan.courseID, courseID != PlannedActivity.noCourseID,
              let segmentID = plan.testSegmentID, segmentID != PlannedActivity.noCourseID else { return }
        let segment = try await course(segmentID, context)
        guard try await course(courseID, context).range(of: segment.points) != nil else {
            throw DraftRefused(
                "The course doesn't contain the test segment '\(segment.name)'. get_course with testSegmentID says where it misses it.")
        }
    }

    /// Refuses a segment of its own on a workout that isn't a performance test.
    static func checkTakesSegment(_ plan: PlannedActivity, _ workout: StructuredWorkout?) throws {
        guard let segmentID = plan.testSegmentID, segmentID != PlannedActivity.noCourseID, let workout else { return }
        guard WorkoutKind(purpose: workout.purpose, sessionType: workout.sessionType) == .test else {
            throw DraftRefused("'\(workout.name)' is not a performance test, so it takes no test segment.")
        }
    }

    /// The planned workout `id` as the draft has it.
    static func draftPlan(_ id: UUID, _ context: ToolContext) async throws -> PlannedActivity {
        guard let found = await context.sandbox.plans.first(where: { $0.id == id }) else { throw DraftRefused("There is no planned workout \(id.uuidString).") }
        return found
    }

    /// The course and segment names `plan` is run with: its own, else its test's default, else (for the course) that
    /// of a race that day.
    struct Resolver {
        var names: [UUID: String] = [:]
        var courseDefaults: [UUID: UUID] = [:]
        var segmentDefaults: [UUID: UUID] = [:]
        var races: [Race] = []
        var calendar = Calendar(identifier: .gregorian)

        init(_ context: ToolContext, in range: ClosedRange<Date>) async throws {
            guard let store = context.stores.courseStore else { return }
            names = try await ToolCourses.names(context)
            courseDefaults = try await store.templateCourseDefaults()
            segmentDefaults = try await store.templateTestSegments()
            races = try await context.stores.raceStore.races(in: range)
            calendar.timeZone = context.athlete.timeZone
        }

        func course(of plan: PlannedActivity, workout: StructuredWorkout?) -> (id: UUID, name: String)? {
            var id = plan.courseID ?? workout?.templateID.flatMap { courseDefaults[$0] }
            if id == nil, plan.courseID == nil {
                let order = RacePriority.allCases
                id = races.filter { calendar.isDate($0.date, inSameDayAs: plan.date) && $0.courseID != nil }
                    .min { (order.firstIndex(of: $0.priority) ?? 0) < (order.firstIndex(of: $1.priority) ?? 0) }?.courseID
            }
            return named(id)
        }

        func segment(of plan: PlannedActivity, workout: StructuredWorkout?) -> (id: UUID, name: String)? {
            named(plan.testSegmentID ?? workout?.templateID.flatMap { segmentDefaults[$0] })
        }

        private func named(_ id: UUID?) -> (id: UUID, name: String)? {
            id.flatMap { id in names[id].map { (id, $0) } }
        }
    }
}
