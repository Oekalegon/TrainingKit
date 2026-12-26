import Foundation
import Testing
import TrainingCore
@testable import TrainingTools

@Suite("Draft plan tools and approval (KIT-20)")
struct DraftToolsTests {
    private let today = Date(timeIntervalSince1970: 1_766_232_000)  // 2025-12-20T12:00:00Z

    private func day(_ offset: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: today))!
    }

    private struct World {
        var store: InMemoryStore
        var stores: StoreSet
        var sandbox: PlanSandbox
        var context: ToolContext
        var easy: StructuredWorkout
        var current: TrainingPlan
        /// Completed yesterday, upcoming tomorrow and in three days.
        var done: PlannedActivity
        var next: PlannedActivity
        var later: PlannedActivity
    }

    private func makeWorld(completed: Bool = true) async throws -> World {
        let store = InMemoryStore()
        let athlete = AthleteProfile.fixture()
        try await store.save(athlete)
        let easy = StructuredWorkout(
            name: "Easy 45", sport: .running,
            blocks: [WorkoutBlock(steps: [WorkoutStep(kind: .work, goal: .time(2_700), target: .heartRateZone(2))])])
        try await store.upsert([easy])
        let current = TrainingPlan(name: "Current", status: .active, createdDate: day(-100))
        try await store.upsertTrainingPlan(current)
        let done = PlannedActivity(
            workoutID: easy.id, date: day(-1), completedActivityID: completed ? UUID() : nil, planID: current.id)
        let next = PlannedActivity(workoutID: easy.id, date: day(1), planID: current.id)
        let later = PlannedActivity(workoutID: easy.id, date: day(3), planID: current.id)
        try await store.upsert([done, next, later])
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store,
            athleteStore: store, trainingPlanStore: store)
        let sandbox = try await PlanSandbox(snapshotOf: stores, range: day(-60)...day(200))
        let context = ToolContext(stores: stores, sandbox: sandbox, today: today, athlete: athlete)
        return World(
            store: store, stores: stores, sandbox: sandbox, context: context, easy: easy, current: current, done: done,
            next: next, later: later)
    }

    private func allPlans(_ world: World) async throws -> [PlannedActivity] {
        try await world.store.plans(in: day(-60)...day(200))
    }

    private var intervals: CreateWorkoutTool.Input {
        .init(
            name: "6 x 800 m", sport: "running", sessionType: "interval",
            blocks: [.init(repetitions: 6, steps: [.init(kind: "work", meters: 800, heartRateZone: 4)])])
    }

    @Test("the tools' changes stay in the draft until it is committed, and the diff shows them")
    func editCurrentPlan() async throws {
        let world = try await makeWorld()
        let workout = try await CreateWorkoutTool().run(intervals, context: world.context).workoutID
        let ids = try await AddPlannedActivityTool().run(
            .init(planned: [.init(date: "2025-12-22", workoutID: workout)]), context: world.context
        ).ids
        _ = try await MovePlannedActivityTool().run(.init(id: world.next.id, date: "2025-12-24"), context: world.context)
        _ = try await RemovePlannedActivityTool().run(.init(ids: [world.later.id]), context: world.context)

        let diff = await world.sandbox.diff()
        #expect(diff.plans.added.map(\.id) == ids)
        #expect(diff.plans.modified.map(\.id) == [world.next.id])
        #expect(diff.plans.previous == [world.next])
        #expect(diff.plans.removed == [world.later])
        #expect(diff.workouts.added.map(\.id) == [workout])
        #expect(diff.newPlan == nil)
        #expect(try await allPlans(world).count == 3, "nothing is stored before approval")
        #expect(try await world.store.workout(id: workout) == nil)

        let read = try await DiffSandboxTool().run(.init(), context: world.context)
        #expect(read.hasChanges && read.added == 1 && read.changed == 1)
        #expect(read.removed.map(\.id) == [world.later.id])
        #expect(read.planned.map(\.status) == ["added", "changed"])

        try await world.sandbox.commit(to: world.stores, expectedRevision: diff.revision, today: today)
        let plans = try await allPlans(world)
        #expect(Set(plans.map(\.id)) == Set([world.done.id, world.next.id] + ids))
        #expect(plans.allSatisfy { $0.planID == world.current.id })
        #expect(try await world.store.plan(id: world.next.id)?.date == day(4))
        #expect(try await world.store.workout(id: workout) != nil)
    }

    @Test("a created workout the draft doesn't plan is not stored")
    func unusedWorkout() async throws {
        let world = try await makeWorld()
        let workout = try await CreateWorkoutTool().run(intervals, context: world.context).workoutID
        #expect(await world.sandbox.diff().isEmpty)
        try await world.sandbox.commit(to: world.stores, today: today)
        #expect(try await world.store.workout(id: workout) == nil)
    }

    @Test("a new plan's draft becomes the current plan, and the old one is kept as history")
    func newPlanIsPromoted() async throws {
        let world = try await makeWorld()
        _ = try await StartDraftPlanTool().run(.init(name: "Spring"), context: world.context)
        let nextID = world.next.id
        try await world.sandbox.edit(asOf: today) { draft in
            for index in draft.plans.indices where draft.plans[index].id == nextID { draft.plans[index].notes = "Strides" }
        }
        _ = try await RemovePlannedActivityTool().run(.init(ids: [world.later.id]), context: world.context)
        let diff = await world.sandbox.diff()
        #expect(diff.newPlan?.name == "Spring")
        #expect(diff.plans.removed == [world.later], "past and completed workouts aren't shown as removed")
        #expect(diff.plans.added.isEmpty)
        #expect(try await world.store.trainingPlans().count == 1)

        try await world.sandbox.commit(to: world.stores, expectedRevision: diff.revision, today: today)
        let plans = try await world.store.trainingPlans()
        let new = try #require(plans.first { $0.name == "Spring" })
        #expect(new.status == .active)
        let old = try #require(plans.first { $0.id == world.current.id })
        #expect(old.status == .cancelled && old.cancelledDate == day(0))
        let stored = try await allPlans(world)
        #expect(stored.filter { $0.planID == world.current.id }.count == 3, "the old plan keeps its workouts")
        let copies = stored.filter { $0.planID == new.id }
        #expect(copies.map(\.date) == [world.next.date] && copies.first?.id != world.next.id)
        #expect(copies.first?.notes == "Strides")
        #expect(try await world.stores.activePlannedActivities(in: day(0)...day(200)).map(\.planID) == [new.id])
    }

    @Test("a replaced plan with nothing completed becomes a draft")
    func unfollowedPlanBecomesDraft() async throws {
        let world = try await makeWorld(completed: false)
        _ = try await StartDraftPlanTool().run(.init(name: "Spring", copyCurrent: false), context: world.context)
        #expect(await world.sandbox.plans.isEmpty)
        try await world.sandbox.commit(to: world.stores, today: today)
        #expect(try await world.store.trainingPlan(id: world.current.id)?.status == .draft)
    }

    @Test("cycles are laid out in a new plan's draft only, and are stored with the new plan")
    func cycles() async throws {
        let world = try await makeWorld()
        let race = Race(name: "Marathon", date: day(70), priority: .primary, distanceMeters: 42_195)
        try await world.store.upsert([race])
        let input = LayoutCyclesTool.Input(raceID: race.id, blocks: [.init(phase: "base", weeks: 8), .init(phase: "taper", weeks: 2)])
        await #expect(throws: DraftRefused.self) { try await LayoutCyclesTool().run(input, context: world.context) }

        _ = try await StartDraftPlanTool().run(.init(name: "Marathon", targetRaceID: race.id), context: world.context)
        let output = try await LayoutCyclesTool().run(input, context: world.context)
        #expect(output.cycles.contains { $0.level == "macro" } && output.cycles.contains { $0.level == "micro" })
        // Named after the plan: they stay once it is active, so they mustn't call it a draft.
        #expect(output.cycles.allSatisfy { $0.name.hasPrefix("Marathon") })

        // A later conversation has only the diff to learn the draft's cycles from (KIT-21).
        let read = try await DiffSandboxTool().run(.init(), context: world.context)
        #expect(read.cycles == output.cycles && !read.cyclesTruncated)
        #expect(read.newPlanTargetRaceID == race.id)
        #expect(read.cycles.contains { $0.level == "micro" && $0.loadRole == "recovery" })
        let first = try await DiffSandboxTool().run(.init(to: "2025-12-31"), context: world.context)
        #expect(!first.cycles.isEmpty && first.cycles.count < read.cycles.count)
        let reversed = try await DiffSandboxTool().run(.init(to: "2025-12-19"), context: world.context)
        #expect(reversed.cycles.isEmpty)

        try await world.sandbox.commit(to: world.stores, today: today)
        let new = try #require(try await world.store.trainingPlans().first { $0.status == .active })
        let stored = try await world.store.cycles(in: day(-60)...day(200))
        #expect(stored.count == output.cycles.count && stored.allSatisfy { $0.planID == new.id })
        #expect(new.macroCycleID == stored.first { $0.level == .macro }?.id)
    }

    @Test("layout_cycles lays out micro cycles of the asked length, 7 days unless told otherwise", arguments: [nil, 10, 14])
    func cycleLength(microDays: Int?) async throws {
        let world = try await makeWorld()
        let race = Race(name: "Marathon", date: day(70), priority: .primary, distanceMeters: 42_195)
        try await world.store.upsert([race])
        _ = try await StartDraftPlanTool().run(.init(name: "Marathon", targetRaceID: race.id), context: world.context)
        let blocks: [LayoutCyclesTool.Input.Block] = [.init(phase: "base", weeks: 3), .init(phase: "taper", weeks: 1)]

        let output = try await LayoutCyclesTool().run(
            .init(raceID: race.id, blocks: blocks, pattern: "2:1", microDays: microDays), context: world.context)
        let micros = output.cycles.filter { $0.level == "micro" }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        let lengths = try micros.map {
            let from = try #require(formatter.date(from: $0.from))
            let to = try #require(formatter.date(from: $0.to))
            return Int(to.timeIntervalSince(from) / 86_400) + 1
        }
        // All four fit before the race, so none is cut short by the start.
        #expect(lengths == Array(repeating: microDays ?? 7, count: 4))
        #expect(micros.contains { $0.loadRole == "recovery" })
    }

    @Test("layout_cycles refuses a micro cycle length other than 7, 10 or 14 days", arguments: [0, 9, 21])
    func cycleLengthRefused(microDays: Int) async throws {
        let world = try await makeWorld()
        let race = Race(name: "Marathon", date: day(70), priority: .primary, distanceMeters: 42_195)
        try await world.store.upsert([race])
        _ = try await StartDraftPlanTool().run(.init(name: "Marathon", targetRaceID: race.id), context: world.context)
        let input = LayoutCyclesTool.Input(raceID: race.id, blocks: [.init(phase: "base", weeks: 3)], microDays: microDays)
        await #expect(throws: DraftRefused.self) { try await LayoutCyclesTool().run(input, context: world.context) }
    }

    @Test("a drafted run on a day the athlete can't run is a finding in the draft and in what_if")
    func weekdayPreference() async throws {
        let world = try await makeWorld()
        var athlete = world.context.athlete
        athlete.runAvailability = RunAvailability(slots: [.monday: [.morning]])
        try await world.store.save(athlete)
        let sandbox = try await PlanSandbox(snapshotOf: world.stores, range: day(-60)...day(200))
        let simulated = await sandbox.simulate(engine: DefaultSeriesEngine(), evaluator: PlanEvaluator(), today: today)
        let found = simulated.evaluation.findings.filter { $0.rule == .weekdayPreference }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = athlete.timeZone
        #expect(!found.isEmpty && found.allSatisfy { calendar.component(.weekday, from: $0.day) != Weekday.monday.rawValue })
    }

    @Test("past and completed workouts can't be changed, and a failed call changes nothing")
    func history() async throws {
        let world = try await makeWorld()
        let revision = await world.sandbox.revision
        await #expect(throws: DraftRefused.self) {
            try await RemovePlannedActivityTool().run(.init(ids: [world.next.id, world.done.id]), context: world.context)
        }
        await #expect(throws: DraftRefused.self) {
            try await MovePlannedActivityTool().run(.init(id: world.next.id, date: "2025-12-19"), context: world.context)
        }
        await #expect(throws: DraftRefused.self) {
            try await AddPlannedActivityTool().run(
                .init(planned: [.init(date: "2025-12-22", workoutID: UUID())]), context: world.context)
        }
        #expect(await world.sandbox.revision == revision)
    }

    @Test("approving a draft that changed after it was reviewed is refused")
    func changedSinceReview() async throws {
        let world = try await makeWorld()
        _ = try await RemovePlannedActivityTool().run(.init(ids: [world.later.id]), context: world.context)
        let reviewed = await world.sandbox.diff().revision
        _ = try await RemovePlannedActivityTool().run(.init(ids: [world.next.id]), context: world.context)
        await #expect(throws: PlanSandboxError.changedSinceReview) {
            try await world.sandbox.commit(to: world.stores, expectedRevision: reviewed, today: today)
        }
        #expect(try await allPlans(world).count == 3)
    }

    @Test("a workout the athlete changed after the draft started is not overwritten", arguments: [false, true])
    func committedPlanChanged(newPlan: Bool) async throws {
        let world = try await makeWorld()
        if newPlan { _ = try await StartDraftPlanTool().run(.init(name: "Spring"), context: world.context) }
        _ = try await MovePlannedActivityTool().run(.init(id: world.next.id, date: "2025-12-25"), context: world.context)
        var moved = world.next
        moved.date = day(2)
        try await world.store.upsert([moved])
        await #expect(throws: PlanSandboxError.committedPlanChanged) {
            try await world.sandbox.commit(to: world.stores, today: today)
        }
        #expect(try await world.store.plan(id: world.next.id) == moved)
        #expect(try await world.store.trainingPlans().count == 1)
        // A refused commit leaves the draft open to discard or change.
        await world.sandbox.reset()
        #expect(await world.sandbox.diff().isEmpty)
    }

    @Test("a committed or closed sandbox takes no more changes")
    func closed() async throws {
        let world = try await makeWorld()
        await world.sandbox.close()
        await #expect(throws: PlanSandboxError.closed) {
            try await CreateWorkoutTool().run(intervals, context: world.context)
        }
        await #expect(throws: PlanSandboxError.closed) { try await world.sandbox.commit(to: world.stores) }
    }

    @Test("a refresh takes a new snapshot only while nothing is drafted")
    func refresh() async throws {
        let world = try await makeWorld()
        let added = PlannedActivity(workoutID: world.easy.id, date: day(5), planID: world.current.id)
        try await world.store.upsert([added])
        try await world.sandbox.refreshIfUnchanged(from: world.stores, range: day(-60)...day(200), races: [])
        #expect(await world.sandbox.plans.count == 4)
        _ = try await RemovePlannedActivityTool().run(.init(ids: [added.id]), context: world.context)
        try await world.sandbox.refreshIfUnchanged(from: world.stores, range: day(-60)...day(200), races: [])
        #expect(await world.sandbox.plans.count == 3, "the draft is kept")
    }

    @Test("a workout made but not yet planned survives a refresh")
    func refreshKeepsNewWorkout() async throws {
        let world = try await makeWorld()
        let workout = try await CreateWorkoutTool().run(intervals, context: world.context).workoutID
        try await world.sandbox.refreshIfUnchanged(from: world.stores, range: day(-60)...day(200), races: [])
        _ = try await AddPlannedActivityTool().run(
            .init(planned: [.init(date: "2025-12-22", workoutID: workout)]), context: world.context)
    }

    @Test("a date more than two years ahead is refused")
    func farFuture() async throws {
        let world = try await makeWorld()
        await #expect(throws: DraftRefused.self) {
            try await AddPlannedActivityTool().run(
                .init(planned: [.init(date: "9999-01-01", workoutID: world.easy.id)]), context: world.context)
        }
    }

    @Test("a draft whose days have passed can't be approved", arguments: [false, true])
    func outOfDate(newPlan: Bool) async throws {
        let world = try await makeWorld()
        if newPlan { _ = try await StartDraftPlanTool().run(.init(name: "Spring"), context: world.context) }
        _ = try await MovePlannedActivityTool().run(.init(id: world.next.id, date: "2025-12-22"), context: world.context)
        await #expect(throws: PlanSandboxError.outOfDate) {
            try await world.sandbox.commit(to: world.stores, today: day(3))
        }
        #expect(try await world.store.plan(id: world.next.id) == world.next)
    }

    @Test("a scheduled library workout deleted after the draft started stops the approval")
    func deletedWorkout() async throws {
        let world = try await makeWorld()
        _ = try await AddPlannedActivityTool().run(
            .init(planned: [.init(date: "2025-12-22", workoutID: world.easy.id)]), context: world.context)
        try await world.store.deleteWorkout(id: world.easy.id)
        await #expect(throws: PlanSandboxError.committedPlanChanged) {
            try await world.sandbox.commit(to: world.stores, today: today)
        }
    }

    @Test("cycles changed after a new plan's draft started stop the approval")
    func cyclesChanged() async throws {
        let world = try await makeWorld()
        _ = try await StartDraftPlanTool().run(.init(name: "Spring"), context: world.context)
        try await world.store.upsert([
            TrainingCycle(level: .macro, phase: .base, name: "New", dateRange: day(0)...day(20), planID: world.current.id)
        ])
        await #expect(throws: PlanSandboxError.committedPlanChanged) {
            try await world.sandbox.commit(to: world.stores, today: today)
        }
    }

    @Test("a moved workout leaves its cycle, and another workout drops the hand-set load")
    func moveClearsStale() async throws {
        let world = try await makeWorld()
        var next = world.next
        next.cycleID = UUID()
        next.expectedLoadOverride = 80
        try await world.store.upsert([next])
        try await world.sandbox.refreshIfUnchanged(from: world.stores, range: day(-60)...day(200), races: [])
        let other = try await CreateWorkoutTool().run(intervals, context: world.context).workoutID
        _ = try await MovePlannedActivityTool().run(
            .init(id: next.id, date: "2025-12-25", workoutID: other), context: world.context)
        let moved = try #require(await world.sandbox.plans.first { $0.id == next.id })
        #expect(moved.cycleID == nil && moved.expectedLoadOverride == nil)
    }

    @Test("the draft's findings include race-day form for a race with a time of day")
    func raceWithTime() async throws {
        let world = try await makeWorld()
        let race = Race(name: "Morning", date: day(60).addingTimeInterval(9 * 3_600), priority: .primary, distanceMeters: 10_000)
        try await world.sandbox.refreshIfUnchanged(from: world.stores, range: day(-60)...day(200), races: [race])
        let result = await world.sandbox.simulate(
            engine: DefaultSeriesEngine(), evaluator: PlanEvaluator(), today: today,
            guardrails: PlanGuardrails(minTSBOnRaceDay: 500, maxTSBOnRaceDay: 600))
        #expect(result.evaluation.findings.contains { $0.rule == .raceDayTSB })
    }

    @Test("a new plan keeps the target race, takes the laid-out one, and points at the macro-cycle still running")
    func targetAndMacro() async throws {
        let world = try await makeWorld()
        let race = Race(name: "10k", date: day(40), priority: .primary, distanceMeters: 10_000)
        try await world.store.upsert([race])
        var current = world.current
        current.targetRaceID = race.id
        try await world.store.upsertTrainingPlan(current)
        try await world.store.upsert([
            TrainingCycle(level: .macro, phase: .base, name: "Last", dateRange: day(-50)...day(-20), planID: current.id),
            TrainingCycle(level: .macro, phase: .build, name: "Now", dateRange: day(-10)...day(40), planID: current.id),
        ])
        try await world.sandbox.refreshIfUnchanged(from: world.stores, range: day(-60)...day(200), races: [])
        await #expect(throws: DraftRefused.self) {
            try await StartDraftPlanTool().run(.init(name: "Spring", targetRaceID: UUID()), context: world.context)
        }
        _ = try await StartDraftPlanTool().run(.init(name: "Spring"), context: world.context)
        #expect(await world.sandbox.newPlan?.targetRaceID == race.id)
        try await world.sandbox.commit(to: world.stores, today: today)
        let new = try #require(try await world.store.trainingPlans().first { $0.status == .active })
        let macro = try await world.store.cycles(in: day(-60)...day(200)).first { $0.id == new.macroCycleID }
        #expect(macro?.name == "Now" && new.targetRaceID == race.id)
    }

    @Test("a failed activation leaves no copy behind, and the draft can be approved again")
    func failedActivation() async throws {
        let world = try await makeWorld()
        _ = try await StartDraftPlanTool().run(.init(name: "Spring"), context: world.context)
        var broken = world.stores
        broken.trainingPlanStore = FailingActivation(store: world.store)
        await #expect(throws: FailingActivation.Failed.self) {
            try await world.sandbox.commit(to: broken, today: today)
        }
        #expect(try await world.store.trainingPlans().map(\.id) == [world.current.id])
        try await world.sandbox.commit(to: world.stores, today: today)
        #expect(try await world.store.trainingPlans().count == 2)
    }

    @Test("a closed sandbox refuses a reset")
    func closedReset() async throws {
        let world = try await makeWorld()
        await world.sandbox.close()
        await #expect(throws: PlanSandboxError.closed) { try await ResetDraftTool().run(.init(), context: world.context) }
    }

    @Test("with only an unplanned workout, the snapshot follows the plan and keeps the workout")
    func unplannedWorkoutDoesNotFreeze() async throws {
        let world = try await makeWorld()
        let made = try await CreateWorkoutTool().run(intervals, context: world.context).workoutID
        let added = PlannedActivity(workoutID: world.easy.id, date: day(5), planID: world.current.id)
        try await world.store.upsert([added])
        try await world.sandbox.refreshIfUnchanged(from: world.stores, range: day(-60)...day(200), races: [])
        #expect(await world.sandbox.plans.contains { $0.id == added.id })
        #expect(await world.sandbox.workouts.contains { $0.id == made })
    }

    @Test("notes are drafted on cycles and planned workouts, read back, and written only on approval")
    func notes() async throws {
        let world = try await makeWorld()
        let cycle = TrainingCycle(level: .meso, phase: .base, name: "Base", dateRange: day(-7)...day(20), planID: world.current.id)
        try await world.store.upsert([cycle])
        let sandbox = try await PlanSandbox(snapshotOf: world.stores, range: day(-60)...day(200))
        let context = ToolContext(stores: world.stores, sandbox: sandbox, today: today, athlete: world.context.athlete)

        let set = try await SetNotesTool().run(
            .init(cycles: [.init(id: cycle.id, notes: " Aerobic base. ")], planned: [.init(id: world.next.id, notes: "Easy.")]),
            context: context)
        #expect(set == .init(cycles: 1, planned: 1))
        let read = try await DiffSandboxTool().run(.init(), context: context)
        #expect(read.cycles.first?.notes == "Aerobic base.")
        #expect(read.planned.first { $0.id == world.next.id }?.notes == "Easy.")
        // The read tools show the approved plan until then.
        let listed = try await ListCyclesTool().run(.init(from: "2025-12-01", to: "2026-01-31"), context: context)
        #expect(listed.cycles.first?.notes == nil)

        try await sandbox.commit(to: world.stores, today: today)
        #expect(try await world.store.cycles(in: day(-60)...day(200)).first?.notes == "Aerobic base.")
        #expect(try await world.store.plan(id: world.next.id)?.notes == "Easy.")
    }

    @Test("moving keeps the notes unless new ones are given, and an empty string removes them")
    func moveNotes() async throws {
        let world = try await makeWorld()
        _ = try await MovePlannedActivityTool().run(.init(id: world.next.id, notes: "Easy."), context: world.context)
        _ = try await MovePlannedActivityTool().run(.init(id: world.next.id, date: "2025-12-22"), context: world.context)
        #expect(await world.sandbox.plans.first { $0.id == world.next.id }?.notes == "Easy.")
        _ = try await MovePlannedActivityTool().run(.init(id: world.next.id, notes: ""), context: world.context)
        #expect(await world.sandbox.plans.first { $0.id == world.next.id }?.notes == nil)
    }

    @Test("notes that are too long, and a cycle the draft lacks, are refused with nothing changed")
    func notesRefused() async throws {
        let world = try await makeWorld()
        let long = String(repeating: "a", count: DraftSupport.maximumNotesLength + 1)
        await #expect(throws: (any Error).self) {
            try await SetNotesTool().run(.init(planned: [.init(id: world.next.id, notes: long)]), context: world.context)
        }
        await #expect(throws: (any Error).self) {
            try await SetNotesTool().run(
                .init(cycles: [.init(id: UUID(), notes: "x")], planned: [.init(id: world.next.id, notes: "x")]),
                context: world.context)
        }
        #expect(await world.sandbox.diff().isEmpty)
    }

    @Test("layout_cycles keeps the season's notes on the macro and a block's on its first meso, through approval")
    func layoutNotes() async throws {
        let world = try await makeWorld()
        let race = Race(name: "Marathon", date: day(70), priority: .primary, distanceMeters: 42_195)
        try await world.store.upsert([race])
        _ = try await StartDraftPlanTool().run(.init(name: "Marathon", targetRaceID: race.id), context: world.context)
        let output = try await LayoutCyclesTool().run(
            .init(
                raceID: race.id,
                blocks: [.init(phase: "base", weeks: 8, notes: "Volume."), .init(phase: "taper", weeks: 2, notes: "Freshen.")],
                notes: "One peak."),
            context: world.context)
        #expect(output.cycles.first { $0.level == "macro" }?.notes == "One peak.")
        // The base block splits into two meso cycles; only its first carries the block's notes.
        let mesos = output.cycles.filter { $0.level == "meso" }.sorted { $0.from < $1.from }
        #expect(mesos.map(\.notes) == ["Volume.", nil, "Freshen."])
        #expect(output.cycles.filter { $0.level == "micro" }.allSatisfy { $0.notes == nil })

        try await world.sandbox.commit(to: world.stores, today: today)
        let stored = try await world.store.cycles(in: day(-60)...day(200))
        #expect(Set(stored.compactMap(\.notes)) == ["One peak.", "Volume.", "Freshen."])
    }

    @Test("the draft tools are registered with the read tools, and none commits")
    func registry() {
        let schemas = ToolRegistry.trainingTools().schemas()
        let mutating = Set(schemas.filter(\.isMutating).map(\.name))
        #expect(
            mutating == [
                "start_draft_plan", "reset_draft", "create_workout", "add_planned_activity", "move_planned_activity",
                "remove_planned_activity", "layout_cycles", "set_notes",
            ])
        #expect(schemas.count == ToolRegistry.trainingReadTools().schemas().count + 10)
        #expect(!schemas.contains { $0.name.contains("commit") || $0.name.contains("approve") })
    }
}

/// A plan store that can't make a plan the active one.
private struct FailingActivation: TrainingPlanStore {
    struct Failed: Error {}
    let store: InMemoryStore

    func trainingPlans() async throws -> [TrainingPlan] { try await store.trainingPlans() }
    func trainingPlan(id: UUID) async throws -> TrainingPlan? { try await store.trainingPlan(id: id) }
    func upsertTrainingPlan(_ plan: TrainingPlan, cancelingActivePlanOn date: Date?) async throws { throw Failed() }
    func adoptUnassigned(intoActivePlanOrNew newPlan: TrainingPlan) async throws -> Bool { false }
    func insertTrainingPlan(_ plan: TrainingPlan, cycles: [TrainingCycle], plannedActivities: [PlannedActivity]) async throws {
        try await store.insertTrainingPlan(plan, cycles: cycles, plannedActivities: plannedActivities)
    }
    func deleteTrainingPlan(id: UUID) async throws { try await store.deleteTrainingPlan(id: id) }
}
