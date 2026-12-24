import Foundation
import Testing
import TrainingCore
@testable import TrainingTools

@Suite("Workout steps (KIT-29)")
struct GetWorkoutToolTests {
    private let today = Date(timeIntervalSince1970: 1_766_232_000)  // 2025-12-20T12:00:00Z

    private func day(_ offset: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: today))!
    }

    private struct World {
        var store: InMemoryStore
        var context: ToolContext
        var intervals: StructuredWorkout
        var next: PlannedActivity
    }

    private func makeWorld() async throws -> World {
        let store = InMemoryStore()
        let athlete = AthleteProfile.fixture()
        try await store.save(athlete)
        let intervals = StructuredWorkout(
            name: "6 x 800 m", sport: .running,
            blocks: [
                WorkoutBlock(steps: [WorkoutStep(kind: .warmup, goal: .time(600), target: .heartRateZone(1))]),
                WorkoutBlock(
                    steps: [
                        WorkoutStep(kind: .work, goal: .distance(800), target: .pace(225...235)),
                        WorkoutStep(kind: .recovery, goal: .time(90)),
                    ], repetitions: 6),
                WorkoutBlock(steps: [WorkoutStep(kind: .cooldown, goal: .open)]),
            ], sessionType: .interval)
        try await store.upsert([intervals])
        let next = PlannedActivity(workoutID: intervals.id, date: day(1))
        try await store.upsert([next])
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store,
            athleteStore: store, templateStore: store, trainingPlanStore: store)
        let context = ToolContext(
            stores: stores, sandbox: try await PlanSandbox(snapshotOf: stores, range: day(-60)...day(200)), today: today,
            athlete: athlete)
        return World(store: store, context: context, intervals: intervals, next: next)
    }

    private func read(_ world: World, _ input: GetWorkoutTool.Input) async throws -> GetWorkoutTool.Output {
        try await GetWorkoutTool().run(input, context: world.context)
    }

    @Test("blocks, repetitions, goals, targets and totals of a library workout")
    func steps() async throws {
        let world = try await makeWorld()
        let output = try await read(world, .init(workoutIDs: [world.intervals.id]))
        let workout = try #require(output.workouts.first)
        #expect(output.missing.isEmpty && output.planned.isEmpty && workout.inDraft == nil)
        #expect(workout.blocks.map(\.repetitions) == [1, 6, 1])
        #expect(workout.blocks[1].steps.map(\.kind) == ["work", "recovery"])
        #expect(workout.blocks[1].steps[0].meters == 800 && workout.blocks[1].steps[0].seconds == nil)
        #expect(workout.blocks[1].steps[0].target == .init(paceFastSecondsPerKm: 225, paceSlowSecondsPerKm: 235))
        #expect(workout.blocks[1].steps[1].target == nil && workout.blocks[2].steps[0].seconds == nil)
        // Zone 1 by heart-rate reserve: 50 to 60 percent of 140 beats above 50.
        let warmup = try #require(workout.blocks[0].steps[0].target)
        #expect(warmup.heartRateZone == 1 && warmup.heartRateMinBPM == 120 && warmup.heartRateMaxBPM == 134)
        #expect(workout.totalTimedSeconds == 1_140 && workout.totalDistanceMeters == 4_800)
        #expect(workout.parameters == nil)
    }

    @Test("zone positions, phase intensity, other targets and a companion pace")
    func targets() async throws {
        let world = try await makeWorld()
        let targets: [IntensityTarget] = [
            .heartRateZoneRange(3.0...3.4), .phaseIntensity, .heartRateRange(140, 150), .power(250...280), .rpe(7),
        ]
        var steps = targets.map { WorkoutStep(kind: .work, goal: .time(60), target: $0) }
        steps[0].companionTarget = .pace(240.123456...250)
        let workout = StructuredWorkout(name: "Mixed", sport: .running, blocks: [WorkoutBlock(steps: steps)])
        try await world.store.upsert([workout])
        let read = try #require(try await read(world, .init(workoutIDs: [workout.id])).workouts.first).blocks[0].steps
        #expect(read[0].target?.heartRateZoneFrom == 3 && read[0].target?.heartRateZoneTo == 3.4)
        #expect(read[0].target?.heartRateMinBPM != nil)
        #expect(read[0].companionTarget == .init(paceFastSecondsPerKm: 240.12, paceSlowSecondsPerKm: 250))
        #expect(read[1].target == .init(phaseIntensity: true))
        #expect(read[2].target == .init(heartRateMinBPM: 140, heartRateMaxBPM: 150))
        #expect(read[3].target == .init(powerMinWatts: 250, powerMaxWatts: 280))
        #expect(read[4].target == .init(rpe: 7))
    }

    @Test("template parameter values come with their names and the unit they are stored in")
    func parameters() async throws {
        let world = try await makeWorld()
        let workout = try BuiltInWorkoutTemplates.easyRun.instantiate(values: ["duration": 2_700])
        var orphan = try BuiltInWorkoutTemplates.longRun.instantiate()
        orphan.templateID = UUID()
        try await world.store.upsert([workout, orphan])
        let output = try await read(world, .init(workoutIDs: [workout.id, orphan.id]))
        #expect(output.workouts[0].parameters == [.init(key: "duration", name: "Duration", unit: "seconds", value: 2_700)])
        #expect(output.workouts[1].parameters == [.init(key: "distance", value: 20_000)])
    }

    @Test("planned workouts share one copy of their workout, and unknown ids are reported")
    func planned() async throws {
        let world = try await makeWorld()
        let later = PlannedActivity(workoutID: world.intervals.id, date: day(3))
        try await world.store.upsert([later])
        let unknown = UUID()
        let output = try await read(
            world, .init(workoutIDs: [world.intervals.id], plannedIDs: [world.next.id, later.id, later.id, unknown]))
        #expect(output.planned.map(\.date) == ["2025-12-21", "2025-12-23"])
        #expect(output.planned.allSatisfy { $0.workoutID == world.intervals.id && $0.inDraft == nil })
        #expect(output.workouts.map(\.id) == [world.intervals.id])
        #expect(output.missing == [unknown])
    }

    @Test("a planned workout of an inactive plan is not read")
    func inactivePlan() async throws {
        let world = try await makeWorld()
        let plan = TrainingPlan(name: "Old", status: .archived)
        try await world.store.upsertTrainingPlan(plan, cancelingActivePlanOn: nil)
        let old = PlannedActivity(workoutID: world.intervals.id, date: day(2), planID: plan.id)
        try await world.store.upsert([old])
        let output = try await read(world, .init(plannedIDs: [old.id]))
        #expect(output.planned.isEmpty && output.missing == [old.id])
    }

    @Test("draft-made workouts and drafted planned workouts are readable, marked as the draft's")
    func drafted() async throws {
        let world = try await makeWorld()
        let made = try await CreateWorkoutTool().run(
            .init(name: "Hills", sport: "running", blocks: [.init(repetitions: 8, steps: [.init(kind: "work", seconds: 45, rpe: 8)])]),
            context: world.context
        ).workoutID
        let unscheduled = try await read(world, .init(workoutIDs: [made]))
        #expect(unscheduled.workouts.map(\.inDraft) == [true])
        let added = try await AddPlannedActivityTool().run(
            .init(planned: [.init(date: "2025-12-24", workoutID: made)]), context: world.context
        ).ids[0]
        _ = try await MovePlannedActivityTool().run(.init(id: world.next.id, workoutID: made), context: world.context)

        let approved = try await read(world, .init(plannedIDs: [world.next.id, added]))
        #expect(approved.planned.map(\.workoutID) == [world.intervals.id, made])
        #expect(approved.planned.map(\.inDraft) == [nil, true])

        let draft = try await read(world, .init(plannedIDs: [world.next.id, added], draft: true))
        #expect(draft.planned.map(\.workoutID) == [made, made])
        #expect(draft.planned.map(\.inDraft) == [true, true])
        #expect(draft.workouts.map(\.id) == [made] && draft.missing.isEmpty)
    }

    @Test("a workout the draft removed is gone from the draft's view only")
    func draftRemoval() async throws {
        let world = try await makeWorld()
        _ = try await RemovePlannedActivityTool().run(.init(ids: [world.next.id]), context: world.context)
        #expect(try await read(world, .init(plannedIDs: [world.next.id])).planned.count == 1)
        #expect(try await read(world, .init(plannedIDs: [world.next.id], draft: true)).missing == [world.next.id])
    }

    @Test("a call takes 1 to 30 ids")
    func limits() async throws {
        let world = try await makeWorld()
        await #expect(throws: DraftRefused.self) { _ = try await read(world, .init()) }
        await #expect(throws: DraftRefused.self) {
            _ = try await read(world, .init(workoutIDs: (0...GetWorkoutTool.maximumIDs).map { _ in UUID() }))
        }
    }
}
