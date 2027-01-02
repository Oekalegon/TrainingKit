import Foundation
import Testing
import TrainingCore
@testable import TrainingTools

@MainActor
@Suite("Course and test segment tools (KIT-42)")
struct CourseToolsTests {
    private let today = Date(timeIntervalSince1970: 1_766_232_000)  // 2025-12-20T12:00:00Z

    private struct World {
        var context: ToolContext
        var store: InMemoryStore
        var long: Course
        var elsewhere: Course
        var template: UUID
    }

    /// A line due north of `points` points 100 m apart, climbing 1 m each.
    private func line(_ points: Int, longitude: Double = 4) -> [CoursePoint] {
        (0..<points).map { CoursePoint(latitude: 52 + Double($0) * 0.0009, longitude: longitude, altitude: Double($0)) }
    }

    private func makeWorld() async throws -> World {
        let store = InMemoryStore()
        let athlete = AthleteProfile.fixture()
        try await store.save(athlete)
        let long = Course(name: "Long", points: line(41), source: .drawn)
        let elsewhere = Course(name: "Elsewhere", points: line(41, longitude: 5), source: .drawn)
        try await store.saveCourse(long)
        try await store.saveCourse(elsewhere)
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store, athleteStore: store,
            routeStore: store, courseStore: store)
        let model = TrainingModel(stores: stores, athlete: athlete)
        let context = ToolContext(
            stores: stores, sandbox: try await PlanSandbox(snapshotOf: stores), today: today, athlete: athlete, courses: model)
        let template = try #require(try await TestWorkouts.templates(context).first { $0.purpose == .climbTimeTrial }).id
        return World(context: context, store: store, long: long, elsewhere: elsewhere, template: template)
    }

    private func cut(_ world: World, _ start: Double, _ end: Double, name: String = "Segment") async throws -> UUID {
        try await CutCourseTool().run(
            .init(courseID: world.long.id, startMeters: start, endMeters: end, name: name), context: world.context).id
    }

    @Test("a part is cut as a course of its own, and a course is renamed")
    func cutAndRename() async throws {
        let world = try await makeWorld()
        let id = try await cut(world, 500, 2_500)
        let segment = try #require(await world.store.course(id: id))
        #expect(abs(segment.distanceMeters - 2_000) < 1)
        _ = try await RenameCourseTool().run(.init(courseID: id, name: "Climb"), context: world.context)
        #expect(try await world.store.course(id: id)?.name == "Climb")
        // A repeat must not leave a second course: there is no tool to delete one.
        await #expect(throws: DraftRefused.self) {
            try await CutCourseTool().run(
                .init(courseID: world.long.id, startMeters: 500, endMeters: 2_500, name: "climb"), context: world.context)
        }
        await #expect(throws: DraftRefused.self) { try await cut(world, 3_000, 2_000) }
        await #expect(throws: DraftRefused.self) { try await cut(world, 9_000, 10_000) }
    }

    @Test("get_course gives heights and where a segment is missed, not positions")
    func get() async throws {
        let world = try await makeWorld()
        let id = try await cut(world, 500, 2_500)
        let on = try await GetCourseTool().run(.init(courseID: world.long.id, testSegmentID: id), context: world.context)
        #expect(on.testSegment?.isOnCourse == true && on.testSegment?.missed == [])
        #expect(abs((on.testSegment?.onCourse?.fromMeters ?? 0) - 500) < 20)
        #expect(on.profile.count == 51 && on.ascentMeters == 40)
        let off = try await GetCourseTool().run(.init(courseID: world.elsewhere.id, testSegmentID: id), context: world.context)
        #expect(off.testSegment?.isOnCourse == false && off.testSegment?.missed.count == 1)
        let short = try await cut(world, 0, 2_000, name: "Short")
        let partly = try await GetCourseTool().run(.init(courseID: short, testSegmentID: id), context: world.context)
        let missed = try #require(partly.testSegment?.missed.first)
        #expect(abs(missed.fromMeters - 1_530) <= 30 && abs(missed.toMeters - 2_000) < 2)
    }

    @Test("a test's default course and segment are saved at once, and a course without the segment is refused")
    func templateDefaults() async throws {
        let world = try await makeWorld()
        let id = try await cut(world, 500, 2_500)
        let tool = SetTemplateCourseTool()
        let set = try await tool.run(
            .init(templateID: world.template, courseID: world.long.id, testSegmentID: id), context: world.context)
        #expect(set.segmentIsOnCourse == true)
        await #expect(throws: DraftRefused.self) {
            try await tool.run(.init(templateID: world.template, courseID: world.elsewhere.id), context: world.context)
        }
        #expect(try await world.store.templateCourseDefaults()[world.template] == world.long.id)
        let listed = try await ListWorkoutsTool().run(.init(), context: world.context)
        #expect(listed.tests.first { $0.templateID == world.template }?.defaultTestSegmentName == "Segment")
        let cleared = try await tool.run(.init(templateID: world.template, clear: [.course, .testSegment]), context: world.context)
        #expect(cleared.defaultCourseID == nil && cleared.defaultTestSegmentID == nil)
        await #expect(throws: DraftRefused.self) {
            try await tool.run(.init(templateID: UUID(), courseID: world.long.id), context: world.context)
        }
    }

    @Test("a planned workout's course and segment go into the draft, not the store")
    func planned() async throws {
        let world = try await makeWorld()
        let id = try await cut(world, 500, 2_500)
        let added = try await AddPlannedActivityTool().run(
            .init(planned: [.init(date: "2025-12-23", workoutID: world.template, testSegmentID: id.uuidString)]),
            context: world.context)
        let plan = try #require(added.ids.first)
        await #expect(throws: DraftRefused.self) {
            try await MovePlannedActivityTool().run(.init(id: plan, courseID: world.elsewhere.id.uuidString), context: world.context)
        }
        _ = try await MovePlannedActivityTool().run(.init(id: plan, courseID: world.long.id.uuidString), context: world.context)
        let diff = try await DiffSandboxTool().run(.init(), context: world.context)
        let item = try #require(diff.planned.first { $0.id == plan })
        #expect(item.course == "Long" && item.testSegment == "Segment")
        #expect(try await world.store.plan(id: plan) == nil)
        _ = try await MovePlannedActivityTool().run(.init(id: plan, courseID: "none", testSegmentID: "template"), context: world.context)
        let draft = await world.context.sandbox.plans.first { $0.id == plan }
        #expect(draft?.courseID == PlannedActivity.noCourseID && draft?.testSegmentID == nil)
    }

    @Test("a course is made of an activity's route, or part of it, and bad bounds or no route are refused")
    func fromActivity() async throws {
        let world = try await makeWorld()
        let start = today.addingTimeInterval(-86_400)
        let activity = Activity(source: .manual, sport: .running, start: start, duration: 600, distanceMeters: 2_000)
        try await world.store.upsert([activity])
        let tool = CreateCourseFromActivityTool()
        await #expect(throws: DraftRefused.self) {
            try await tool.run(.init(activityID: activity.id, name: "Run"), context: world.context)
        }
        try await world.store.saveRoute(ActivityRoute(
            activityID: activity.id,
            points: line(21).enumerated().map { index, point in
                RoutePoint(
                    latitude: point.latitude, longitude: point.longitude, altitude: point.altitude,
                    timestamp: start.addingTimeInterval(Double(index * 30)))
            }))
        let whole = try await tool.run(.init(activityID: activity.id, name: "Run"), context: world.context)
        #expect(abs(whole.distanceMeters - 2_000) < 10)
        let part = try await tool.run(
            .init(activityID: activity.id, name: "Part", startMeters: 500, endMeters: 1_500), context: world.context)
        #expect(abs(part.distanceMeters - 1_000) < 2)
        await #expect(throws: DraftRefused.self) {
            try await tool.run(.init(activityID: activity.id, name: "Bad", startMeters: 900, endMeters: 100), context: world.context)
        }
    }

    @Test("only a performance test takes a test segment")
    func segmentOnTestsOnly() async throws {
        let world = try await makeWorld()
        let id = try await cut(world, 500, 2_500)
        let easy = try BuiltInWorkoutTemplates.easyRun.instantiate()
        try await world.store.upsert([easy])
        let context = ToolContext(
            stores: world.context.stores, sandbox: try await PlanSandbox(snapshotOf: world.context.stores), today: today,
            athlete: world.context.athlete, courses: world.context.courses)
        await #expect(throws: DraftRefused.self) {
            try await AddPlannedActivityTool().run(
                .init(planned: [.init(date: "2025-12-23", workoutID: easy.id, testSegmentID: id.uuidString)]), context: context)
        }
        let added = try await AddPlannedActivityTool().run(
            .init(planned: [.init(date: "2025-12-23", workoutID: easy.id, courseID: world.long.id.uuidString)]), context: context)
        await #expect(throws: DraftRefused.self) {
            try await MovePlannedActivityTool().run(
                .init(id: try #require(added.ids.first), testSegmentID: id.uuidString), context: context)
        }
    }

    @Test("without a model to save through, courses aren't changed")
    func readOnlyHost() async throws {
        var world = try await makeWorld()
        world.context = ToolContext(
            stores: world.context.stores, sandbox: world.context.sandbox, today: today, athlete: world.context.athlete)
        await #expect(throws: DraftRefused.self) {
            try await RenameCourseTool().run(.init(courseID: world.long.id, name: "X"), context: world.context)
        }
    }
}
