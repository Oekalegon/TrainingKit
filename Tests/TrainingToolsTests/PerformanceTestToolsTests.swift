import Foundation
import Testing
import TrainingCore
@testable import TrainingTools

@Suite("Performance tests in the draft tools (TRN-62)")
struct PerformanceTestToolsTests {
    private let today = Date(timeIntervalSince1970: 1_766_232_000)  // 2025-12-20T12:00:00Z
    private let drift = BuiltInWorkoutTemplates.driftRun
    private let climb = BuiltInWorkoutTemplates.climbTimeTrial

    private func makeContext() async throws -> (ToolContext, InMemoryStore) {
        let store = InMemoryStore()
        let athlete = AthleteProfile.fixture()
        try await store.save(athlete)
        let course = Course(
            name: "Hill", points: [CoursePoint(latitude: 52, longitude: 4), CoursePoint(latitude: 52.1, longitude: 4)], source: .drawn)
        try await store.saveCourse(course)
        try await store.setTemplateCourseDefault(course.id, forTemplate: climb.id, at: today)
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store, athleteStore: store,
            templateStore: store, courseStore: store)
        let context = ToolContext(stores: stores, sandbox: try await PlanSandbox(snapshotOf: stores), today: today, athlete: athlete)
        return (context, store)
    }

    @Test("list_workouts lists the tests with their default course and steady length, on the first page only")
    func listed() async throws {
        let (context, _) = try await makeContext()
        let first = try await ListWorkoutsTool().run(.init(), context: context)
        #expect(Set(first.tests.map(\.purpose)).count == 6)
        #expect(first.tests.first { $0.templateID == climb.id }?.defaultCourseName == "Hill")
        let minutes = first.tests.first { $0.templateID == drift.id }?.steadyMinutes
        #expect(minutes == .init(normal: 60, minimum: 45, maximum: 90))
        #expect(try await ListWorkoutsTool().run(.init(offset: 1), context: context).tests.isEmpty)
    }

    @Test("a test planned by its template id makes one workout with its purpose, reused, and follows the default course")
    func planned() async throws {
        let (context, store) = try await makeContext()
        _ = try await AddPlannedActivityTool().run(
            .init(planned: [
                .init(date: "2026-01-06", workoutID: climb.id), .init(date: "2026-02-03", workoutID: climb.id),
                .init(date: "2026-01-10", workoutID: drift.id, steadyMinutes: 90),
            ]),
            context: context)
        let workouts = await context.sandbox.workouts
        #expect(workouts.count == 2)
        let made = try #require(workouts.first { $0.templateID == climb.id })
        #expect(made.purpose == .climbTimeTrial && made.id != climb.id)
        let steady = try #require(workouts.first { $0.templateID == drift.id }?.blocks.last?.steps.first)
        #expect(steady.goal == .time(5_400))
        try await context.sandbox.commit(to: context.stores, today: today)
        #expect(try await store.workouts().count == 2)
        #expect(try await store.plans(in: Date.distantPast...Date.distantFuture).filter { $0.courseID == nil }.count == 3)
    }

    @Test("a library workout like the test is reused, unless it was moved to another venue")
    func reused() async throws {
        let (context, store) = try await makeContext()
        let template = BuiltInWorkoutTemplates.timeTrial3K
        let library = try template.instantiate(name: template.defaultTitle())
        var moved = try template.instantiate(name: template.defaultTitle())
        moved.venue = .outdoor(.track)
        try await store.upsert([moved, library])
        let fresh = ToolContext(
            stores: context.stores, sandbox: try await PlanSandbox(snapshotOf: context.stores), today: today,
            athlete: context.athlete)
        _ = try await AddPlannedActivityTool().run(.init(planned: [.init(date: "2026-01-06", workoutID: template.id)]), context: fresh)
        #expect(await fresh.sandbox.plans.first?.workoutID == library.id)
    }

    @Test("the athlete's own test templates are listed, removed ones are not")
    func own() async throws {
        let (context, store) = try await makeContext()
        let blocks = BuiltInWorkoutTemplates.timeTrial5K.blocks
        let mine = WorkoutTemplate(name: "My test", sport: .running, parameters: [], blocks: blocks, purpose: .timeTrial5K)
        var removed = WorkoutTemplate(name: "Old test", sport: .running, parameters: [], blocks: blocks, purpose: .timeTrial5K)
        removed.archivedDate = today
        try await store.upsert([mine, removed])
        let listed = try await ListWorkoutsTool().run(.init(), context: context).tests
        #expect(listed.contains { $0.templateID == mine.id })
        #expect(!listed.contains { $0.templateID == removed.id })
    }

    @Test("move_planned_activity takes a test's template id")
    func moved() async throws {
        let (context, _) = try await makeContext()
        let added = try await AddPlannedActivityTool().run(
            .init(planned: [.init(date: "2026-01-06", workoutID: climb.id)]), context: context)
        _ = try await MovePlannedActivityTool().run(.init(id: added.ids[0], workoutID: drift.id), context: context)
        let plan = try #require(await context.sandbox.plans.first)
        let workout = await context.sandbox.workouts.first { $0.id == plan.workoutID }
        #expect(workout?.purpose == .driftRun)
    }

    @Test("steadyMinutes is refused without a steady part, out of range or with a workout's id")
    func refused() async throws {
        let (context, _) = try await makeContext()
        for (id, minutes) in [(climb.id, 60.0), (drift.id, 120.0), (UUID(), 60.0)] {
            await #expect(throws: DraftRefused.self) {
                try await AddPlannedActivityTool().run(
                    .init(planned: [.init(date: "2026-01-06", workoutID: id, steadyMinutes: minutes)]), context: context)
            }
        }
        #expect(await context.sandbox.plans.isEmpty)
        await #expect(throws: DraftRefused.self) {
            try await MovePlannedActivityTool().run(.init(id: UUID(), steadyMinutes: 60), context: context)
        }
    }

    @Test("evaluate_plan's sessions count a hard test as hard and the drift run as easy")
    func hardness() throws {
        let athlete = AthleteProfile.fixture()
        let paradigm = TrainingParadigm(name: "Any")
        let templates = BuiltInWorkoutTemplates.all.filter { $0.purpose != .general }
        #expect(templates.count == 6)
        for template in templates {
            let session = PlannedIntensityClassifier().session(on: today, for: try template.instantiate(), athlete: athlete)
            #expect(paradigm.isHard(session) == (template.purpose != .driftRun), "\(template.name): \(session.intensity)")
        }
    }
}
