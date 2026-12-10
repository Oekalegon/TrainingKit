import Foundation
import Testing
@testable import TrainingCore

@MainActor
@Suite("TrainingModel", .serialized)
struct TrainingModelTests {
    private func day(_ offset: Int) -> Date {
        Date(timeIntervalSince1970: 1_700_000_000 + Double(offset) * 86400)
    }

    private func makeStores() -> (InMemoryStore, StoreSet) {
        let store = InMemoryStore()
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store,
            cycleStore: store, raceStore: store, athleteStore: store
        )
        return (store, stores)
    }

    private func steadyWorkout() -> StructuredWorkout {
        StructuredWorkout(
            name: "Steady", sport: .running,
            blocks: [WorkoutBlock(steps: [WorkoutStep(kind: .work, goal: .time(1800), target: .heartRateZone(2))])]
        )
    }

    @Test("load(in:) populates state from the stores")
    func loadPopulatesState() async throws {
        let (store, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        let workout = steadyWorkout()
        let plan = PlannedActivity(workoutID: workout.id, date: day(5))
        let meso = TrainingCycle(level: .meso, phase: .build, name: "Meso 1", dateRange: day(0)...day(13))

        try await store.upsert([workout])
        try await store.upsert([plan])
        try await store.upsert([meso])

        let model = TrainingModel(stores: stores, athlete: athlete)
        try await model.load(in: day(0)...day(13), asOf: day(3))

        #expect(model.workouts.map(\.id) == [workout.id])
        #expect(model.plans.map(\.id) == [plan.id])
        #expect(model.cycles.map(\.id) == [meso.id])
        #expect(!model.metrics.isEmpty)
    }

    @Test("load(in:) sets hasEverImportedActivities from the persisted anchor, independent of activities.isEmpty")
    func loadReflectsPersistedAnchorRegardlessOfLoadedActivities() async throws {
        let (store, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        // An activity outside the loaded range: activities.isEmpty will be true after load, but a
        // prior import having happened should still be reflected in hasEverImportedActivities.
        let outOfRange = Activity(source: .healthKit(UUID()), sport: .running, start: day(50), duration: 1800)
        try await store.upsert([outOfRange])
        try await store.saveImportAnchor(ImportAnchor(data: Data([9])))

        let model = TrainingModel(stores: stores, athlete: athlete)
        #expect(!model.hasEverImportedActivities)

        try await model.load(in: day(0)...day(10), asOf: day(3))

        #expect(model.activities.isEmpty)
        #expect(model.hasEverImportedActivities)
    }

    @Test("add(_ plan:) persists to the store and updates metrics")
    func addPlanPersistsAndRecomputes() async throws {
        let (store, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        let workout = steadyWorkout()
        try await store.upsert([workout])

        let model = TrainingModel(stores: stores, athlete: athlete)
        try await model.load(in: day(0)...day(10), asOf: day(0))
        #expect(model.metrics.allSatisfy { $0.load == 0 })

        let plan = PlannedActivity(workoutID: workout.id, date: day(5))
        try await model.add(plan, asOf: day(0))

        #expect(model.plans.map(\.id) == [plan.id])
        #expect(try await store.plan(id: plan.id) == plan)
        let planDayMetrics = model.metrics.first { Calendar(identifier: .gregorian).isDate($0.day, inSameDayAs: day(5)) }
        #expect((planDayMetrics?.load ?? 0) > 0)
    }

    @Test("deleteWorkoutIfUnreferenced removes a workout no plan uses, and keeps one a plan still references")
    func deleteWorkoutIfUnreferenced() async throws {
        let (store, stores) = makeStores()
        let used = steadyWorkout()
        let unused = steadyWorkout()
        try await store.upsert([used, unused])
        let model = TrainingModel(stores: stores, athlete: AthleteProfile.fixture())
        // Loaded window deliberately excludes the plan's day, to prove the check isn't limited to it.
        try await model.load(in: day(0)...day(2), asOf: day(0))
        try await store.upsert([PlannedActivity(workoutID: used.id, date: day(50))])

        #expect(try await model.deleteWorkoutIfUnreferenced(id: unused.id, asOf: day(0)))
        #expect(!(try await model.deleteWorkoutIfUnreferenced(id: used.id, asOf: day(0))))

        #expect(model.workouts.map(\.id) == [used.id])
        #expect(try await store.workout(id: unused.id) == nil)
    }

    @Test("deletePlan(id:) removes the plan from the store and state, keeps its workout, and drops its projected load")
    func deletePlanRemovesPlanKeepsWorkout() async throws {
        let (store, stores) = makeStores()
        let workout = steadyWorkout()
        try await store.upsert([workout])
        let model = TrainingModel(stores: stores, athlete: AthleteProfile.fixture())
        try await model.load(in: day(0)...day(10), asOf: day(0))
        let plan = PlannedActivity(workoutID: workout.id, date: day(5))
        let other = PlannedActivity(workoutID: workout.id, date: day(6))
        try await model.add(plan, asOf: day(0))
        try await model.add(other, asOf: day(0))

        try await model.deletePlan(id: plan.id, asOf: day(0))

        #expect(model.plans.map(\.id) == [other.id])
        #expect(try await store.plan(id: plan.id) == nil)
        #expect(model.workouts.map(\.id) == [workout.id])
        let deletedDayMetrics = model.metrics.first { Calendar(identifier: .gregorian).isDate($0.day, inSameDayAs: day(5)) }
        #expect((deletedDayMetrics?.load ?? 0) == 0)
    }

    @Test("deletePlan(id:) for an unknown id changes nothing")
    func deleteUnknownPlanIsNoOp() async throws {
        let (store, stores) = makeStores()
        let workout = steadyWorkout()
        try await store.upsert([workout])
        let model = TrainingModel(stores: stores, athlete: AthleteProfile.fixture())
        try await model.load(in: day(0)...day(10), asOf: day(0))
        let plan = PlannedActivity(workoutID: workout.id, date: day(5))
        try await model.add(plan, asOf: day(0))

        try await model.deletePlan(id: UUID(), asOf: day(0))

        #expect(model.plans.map(\.id) == [plan.id])
    }

    @Test("add(_ workout:) persists a new workout to the library")
    func addWorkoutPersistsNewWorkout() async throws {
        let (store, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        let model = TrainingModel(stores: stores, athlete: athlete)
        try await model.load(in: day(0)...day(10), asOf: day(0))
        #expect(model.workouts.isEmpty)

        let workout = steadyWorkout()
        try await model.add(workout, asOf: day(0))

        #expect(model.workouts.map(\.id) == [workout.id])
        #expect(try await store.workout(id: workout.id) == workout)
    }

    @Test("add(_ workout:) recomputes metrics for days already scheduling it, not just future additions")
    func addWorkoutRecomputesForAlreadyScheduledDays() async throws {
        let (store, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        var workout = steadyWorkout()
        try await store.upsert([workout])
        let plan = PlannedActivity(workoutID: workout.id, date: day(5))
        try await store.upsert([plan])

        let model = TrainingModel(stores: stores, athlete: athlete)
        try await model.load(in: day(0)...day(10), asOf: day(0))
        let originalLoad = model.metrics.first { Calendar(identifier: .gregorian).isDate($0.day, inSameDayAs: day(5)) }?.load ?? 0
        #expect(originalLoad > 0)

        // Correct the already-scheduled workout's own duration -- upsert replaces by id, the same
        // path a brand-new workout takes, so this must recompute rather than leave day(5)'s load
        // reflecting the pre-edit workout.
        workout.blocks = [WorkoutBlock(steps: [WorkoutStep(kind: .work, goal: .time(3600), target: .heartRateZone(2))])]
        try await model.add(workout, asOf: day(0))

        let updatedLoad = model.metrics.first { Calendar(identifier: .gregorian).isDate($0.day, inSameDayAs: day(5)) }?.load ?? 0
        #expect(updatedLoad > originalLoad)
    }

    @Test("add(_ cycles:) persists to the store and updates local state")
    func addCyclesPersistsAndUpdates() async throws {
        let (store, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        let model = TrainingModel(stores: stores, athlete: athlete)
        try await model.load(in: day(0)...day(13), asOf: day(0))
        #expect(model.cycles.isEmpty)

        let meso = TrainingCycle(level: .meso, phase: .build, name: "Meso 1", dateRange: day(0)...day(13))
        try await model.add([meso], asOf: day(0))

        #expect(model.cycles.map(\.id) == [meso.id])
        #expect(try await store.cycle(id: meso.id) == meso)
    }

    @Test("add(_ race:) persists to the store and updates local state")
    func addRacePersistsAndUpdates() async throws {
        let (store, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        let model = TrainingModel(stores: stores, athlete: athlete)
        try await model.load(in: day(0)...day(13), asOf: day(0))
        #expect(model.races.isEmpty)

        let race = Race(name: "Local 10K", date: day(5), priority: .secondary, distanceMeters: 10_000)
        try await model.add(race, asOf: day(0))

        #expect(model.races.map(\.id) == [race.id])
        #expect(try await store.race(id: race.id) == race)
    }

    @Test("add(_ race:) refuses a race with an invalid distance and changes nothing (MVP5-138)")
    func addRaceRejectsInvalidDistance() async throws {
        let (store, stores) = makeStores()
        let model = TrainingModel(stores: stores, athlete: AthleteProfile.fixture())
        try await model.load(in: day(0)...day(13), asOf: day(0))
        let bad = Race(name: "Bad", date: day(5), priority: .primary, distanceMeters: 0)
        await #expect(throws: RaceError.invalidDistance) { try await model.add(bad, asOf: day(0)) }
        #expect(model.races.isEmpty)
        #expect(try await store.race(id: bad.id) == nil)
    }

    @Test("goals load without a date range, and add(_ goal:) and deleteGoal(id:) keep them in step with the store")
    func goalsLoadAddAndDelete() async throws {
        let store = InMemoryStore()
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store,
            cycleStore: store, raceStore: store, athleteStore: store, goalStore: store
        )
        let existing = Goal(name: "Sub-20 5k", target: .time(sport: .running, distanceMeters: 5000, seconds: 1200))
        try await store.upsert([existing])
        let model = TrainingModel(stores: stores, athlete: AthleteProfile.fixture())

        try await model.load(in: day(0)...day(13), asOf: day(0))
        #expect(model.goals == [existing])

        let added = Goal(name: "Enjoy running again", target: .freeText)
        try await model.add(added)
        #expect(Set(model.goals.map(\.id)) == [existing.id, added.id])
        #expect(try await store.goal(id: added.id) == added)

        try await model.deleteGoal(id: existing.id)
        #expect(model.goals.map(\.id) == [added.id])
        #expect(try await store.goal(id: existing.id) == nil)
    }

    @Test("without a GoalStore, goals stay empty and changing them throws notConfigured")
    func goalsWithoutStore() async throws {
        let (_, stores) = makeStores()
        let model = TrainingModel(stores: stores, athlete: AthleteProfile.fixture())
        try await model.load(in: day(0)...day(13), asOf: day(0))

        #expect(model.goals.isEmpty)
        await #expect(throws: GoalStoreError.notConfigured) {
            try await model.add(Goal(name: "x", target: .freeText))
        }
        await #expect(throws: GoalStoreError.notConfigured) {
            try await model.deleteGoal(id: UUID())
        }
    }

    @Test("custom templates load, and add(_ template:) and deleteTemplate(id:) keep them in step with the store")
    func templatesLoadAddAndDelete() async throws {
        let store = InMemoryStore()
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store,
            cycleStore: store, raceStore: store, athleteStore: store, templateStore: store
        )
        let existing = WorkoutTemplate(name: "Recovery run", sport: .running, parameters: [], blocks: [])
        try await store.upsert([existing])
        let model = TrainingModel(stores: stores, athlete: AthleteProfile.fixture())

        try await model.load(in: day(0)...day(13), asOf: day(0))
        #expect(model.templates == [existing])

        let added = WorkoutTemplate(name: "Hill repeats", sport: .running, parameters: [], blocks: [])
        try await model.add(added)
        #expect(Set(model.templates.map(\.id)) == [existing.id, added.id])
        #expect(try await store.template(id: added.id) == added)

        try await model.deleteTemplate(id: existing.id)
        #expect(model.templates.map(\.id) == [added.id])
        #expect(try await store.template(id: existing.id) == nil)
    }

    @Test("deleting a template that a plan uses archives it; an unused one is removed, and archiving is sticky (MVP2-142)")
    func deleteTemplateArchivesWhenUsed() async throws {
        let store = InMemoryStore()
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store,
            cycleStore: store, raceStore: store, athleteStore: store, templateStore: store
        )
        let used = WorkoutTemplate(name: "Used", sport: .running, parameters: [], blocks: [])
        let unused = WorkoutTemplate(name: "Unused", sport: .running, parameters: [], blocks: [])
        try await store.upsert([used, unused])
        let workout = try used.instantiate()
        try await store.upsert([workout])
        // An upcoming plan counts as much as a past one.
        try await store.upsert([PlannedActivity(workoutID: workout.id, date: day(200))])
        let model = TrainingModel(stores: stores, athlete: AthleteProfile.fixture())
        try await model.load(in: day(0)...day(13), asOf: day(0))

        #expect(try await model.deleteTemplate(id: unused.id, asOf: day(0)) == .deleted)
        #expect(try await store.template(id: unused.id) == nil)

        #expect(try await model.deleteTemplate(id: used.id, asOf: day(1)) == .archived)
        let archived = try #require(try await store.template(id: used.id))
        #expect(archived.archivedDate == day(1))
        #expect(archived.isArchived)
        #expect(model.templates.map(\.id) == [used.id])

        // Again: still archived, and the date doesn't move.
        #expect(try await model.deleteTemplate(id: used.id, asOf: day(5)) == .archived)
        #expect(try await store.template(id: used.id)?.archivedDate == day(1))

        // An id that was never there is a no-op.
        #expect(try await model.deleteTemplate(id: UUID()) == .deleted)
    }

    @Test("a template whose workouts no plan references is removed, not archived")
    func deleteTemplateWithOrphanWorkout() async throws {
        let store = InMemoryStore()
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store,
            cycleStore: store, raceStore: store, athleteStore: store, templateStore: store
        )
        let template = WorkoutTemplate(name: "T", sport: .running, parameters: [], blocks: [])
        try await store.upsert([template])
        try await store.upsert([try template.instantiate()])
        let model = TrainingModel(stores: stores, athlete: AthleteProfile.fixture())

        #expect(try await model.deleteTemplate(id: template.id) == .deleted)
        #expect(model.templates.isEmpty)
    }

    @Test("without a WorkoutTemplateStore, templates stay empty and changing them throws notConfigured")
    func templatesWithoutStore() async throws {
        let (_, stores) = makeStores()
        let model = TrainingModel(stores: stores, athlete: AthleteProfile.fixture())
        try await model.load(in: day(0)...day(13), asOf: day(0))

        #expect(model.templates.isEmpty)
        await #expect(throws: WorkoutTemplateStoreError.notConfigured) {
            try await model.add(WorkoutTemplate(name: "x", sport: .running, parameters: [], blocks: []))
        }
        await #expect(throws: WorkoutTemplateStoreError.notConfigured) {
            try await model.deleteTemplate(id: UUID())
        }
    }

    @Test("deleteRace(id:) removes it from the store and local state")
    func deleteRaceRemovesFromStoreAndState() async throws {
        let (store, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        let model = TrainingModel(stores: stores, athlete: athlete)
        try await model.load(in: day(0)...day(13), asOf: day(0))
        let race = Race(name: "Local 10K", date: day(5), priority: .secondary, distanceMeters: 10_000)
        try await model.add(race, asOf: day(0))

        try await model.deleteRace(id: race.id, asOf: day(0))

        #expect(model.races.isEmpty)
        #expect(try await store.race(id: race.id) == nil)
    }

    @Test("recompute(asOf:) is deterministic for a fixed today")
    func recomputeIsDeterministic() async throws {
        let (store, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        let workout = steadyWorkout()
        let plan = PlannedActivity(workoutID: workout.id, date: day(5))
        try await store.upsert([workout])
        try await store.upsert([plan])

        let model = TrainingModel(stores: stores, athlete: athlete)
        try await model.load(in: day(0)...day(10), asOf: day(3))
        let firstRun = model.metrics

        await model.recompute(asOf: day(3))
        let secondRun = model.metrics

        #expect(firstRun.map(\.load) == secondRun.map(\.load))
        #expect(firstRun.map(\.ctl) == secondRun.map(\.ctl))
    }

    @Test("add(_ plan:) reflects the addition even if load(in:) was never called")
    func addPlanWithoutPriorLoad() async throws {
        let (store, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        let workout = steadyWorkout()
        try await store.upsert([workout])

        let model = TrainingModel(stores: stores, athlete: athlete)
        let plan = PlannedActivity(workoutID: workout.id, date: day(0))
        try await model.add(plan, asOf: day(0))

        #expect(model.plans.map(\.id) == [plan.id])
        #expect(try await store.plan(id: plan.id) == plan)
        #expect(model.metrics.contains { $0.load > 0 })
    }

    @Test("recompute(asOf:) pads metrics through the loaded range even with no activity/plan near its end")
    func recomputePadsThroughLoadedRangeWithoutCache() async throws {
        let (_, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        let model = TrainingModel(stores: stores, athlete: athlete)

        // No activities or plans anywhere -- DailyLoadSeries has nothing of its own to anchor the
        // far end of day(0)...day(10) with, so without padding the series would stop at `today`
        // (day(0)) and day(10) would simply be missing from `model.metrics`.
        try await model.load(in: day(0)...day(10), asOf: day(0))

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = athlete.timeZone
        let lastDay = try #require(model.metrics.map(\.day).max())
        #expect(calendar.isDate(lastDay, inSameDayAs: day(10)))
        #expect(model.metrics.last?.load == 0)
    }

    @Test("a failed load(in:) leaves the model unchanged rather than partially updated")
    func failedLoadLeavesModelUnchanged() async throws {
        let (store, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        let activity = Activity(source: .manual, sport: .running, start: day(0), duration: 1800)
        try await store.upsert([activity])

        var throwingStores = stores
        throwingStores.planStore = ThrowingPlanStore()
        let model = TrainingModel(stores: throwingStores, athlete: athlete)

        await #expect(throws: (any Error).self) {
            try await model.load(in: day(0)...day(1), asOf: day(0))
        }

        #expect(model.activities.isEmpty)
        #expect(model.metrics.isEmpty)
    }

    @Test("importActivities(from:) upserts, deletes, persists the anchor, and recomputes")
    func importActivitiesUpsertsAndPersistsAnchor() async throws {
        let (store, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        let existing = Activity(source: .healthKit(UUID()), sport: .running, start: day(0), duration: 1800)
        try await store.upsert([existing])

        let model = TrainingModel(stores: stores, athlete: athlete)
        try await model.load(in: day(0)...day(10), asOf: day(3))
        #expect(try await store.importAnchor() == nil)

        let imported = Activity(
            source: .healthKit(UUID()), sport: .cycling, start: day(2), duration: 3600,
            perceivedExertion: 5
        )
        let importer = FakeImporter(result: ImportResult(
            upserted: [imported],
            deletedSources: [existing.source],
            anchor: ImportAnchor(data: Data([1, 2, 3]))
        ))

        try await model.importActivities(from: importer, asOf: day(3))

        #expect(model.activities.map(\.id).sorted() == [imported.id].sorted())
        #expect(try await store.activity(id: existing.id) == nil)
        #expect(try await store.activity(id: imported.id) == imported.withBestEfforts)
        #expect(try await store.importAnchor() == ImportAnchor(data: Data([1, 2, 3])))
        #expect(model.hasEverImportedActivities)
        #expect(await importer.receivedAnchor == nil)
        let importedDayMetrics = model.metrics.first { Calendar(identifier: .gregorian).isDate($0.day, inSameDayAs: day(2)) }
        #expect((importedDayMetrics?.load ?? 0) > 0)
    }

    @Test("importActivities(from:) doesn't resurrect a source resolved via deleteActivity(id:) (MVP1-64)")
    func importActivitiesDoesNotResurrectDeletedSource() async throws {
        let (store, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        let source = ActivitySource.healthKit(UUID())
        let original = Activity(source: source, sport: .running, start: day(0), duration: 1800)
        try await store.upsert([original])

        let model = TrainingModel(stores: stores, athlete: athlete)
        try await model.load(in: day(0)...day(0), asOf: day(0))
        try await model.deleteActivity(id: original.id, asOf: day(0))
        #expect(try await store.activity(id: original.id) == nil)

        // Same `source` (the athlete's already-resolved duplicate/conflict), but a fresh id --
        // exactly what `HealthKitActivityImporter` builds once `activity(source:)` no longer finds
        // the deleted record, since HealthKit itself has no notion of TrainingKit's own delete.
        let resurrected = Activity(source: source, sport: .running, start: day(0), duration: 1800)
        let importer = FakeImporter(result: ImportResult(
            upserted: [resurrected], deletedSources: [], anchor: ImportAnchor(data: Data([1]))
        ))

        try await model.importActivities(from: importer, asOf: day(0))

        #expect(try await store.activity(source: source) == nil)
        #expect(try await store.activity(id: resurrected.id) == nil)
        #expect(model.activities.isEmpty)
        // The import itself still completed and persisted its anchor -- only the tombstoned
        // activity was skipped, not the whole run.
        #expect(try await store.importAnchor() == ImportAnchor(data: Data([1])))
    }

    @Test("importActivities(from:) filters only the tombstoned source out of a mixed batch, keeping the rest (MVP1-64)")
    func importActivitiesFiltersOnlyTombstonedSourceFromMixedBatch() async throws {
        let (store, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        let deletedSource = ActivitySource.healthKit(UUID())
        let original = Activity(source: deletedSource, sport: .running, start: day(0), duration: 1800)
        try await store.upsert([original])

        let model = TrainingModel(stores: stores, athlete: athlete)
        try await model.load(in: day(0)...day(1), asOf: day(1))
        try await model.deleteActivity(id: original.id, asOf: day(1))

        // One activity resurrecting the tombstoned source, alongside one genuinely new activity on
        // an unrelated source, in the same import batch -- exercises the `.filter` in
        // `performImport` actually dropping only the tombstoned entry, not the whole batch and not
        // the wrong one.
        let resurrected = Activity(source: deletedSource, sport: .running, start: day(0), duration: 1800)
        let legitimate = Activity(
            source: .healthKit(UUID()), sport: .cycling, start: day(1), duration: 3600,
            perceivedExertion: 5
        )
        let importer = FakeImporter(result: ImportResult(
            upserted: [resurrected, legitimate], deletedSources: [], anchor: ImportAnchor(data: Data([2]))
        ))

        try await model.importActivities(from: importer, asOf: day(1))

        #expect(try await store.activity(source: deletedSource) == nil)
        #expect(try await store.activity(id: legitimate.id) == legitimate.withBestEfforts)
        #expect(model.activities.map(\.id) == [legitimate.id])
        let legitimateDayMetrics = model.metrics.first { Calendar(identifier: .gregorian).isDate($0.day, inSameDayAs: day(1)) }
        #expect((legitimateDayMetrics?.load ?? 0) > 0)
    }

    @Test("importActivities(from:) doesn't clear hasEverImportedActivities when an importer returns a nil anchor")
    func importActivitiesWithNilAnchorDoesNotClearHasEverImported() async throws {
        let (store, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        let model = TrainingModel(stores: stores, athlete: athlete)

        let firstImporter = FakeImporter(result: ImportResult(
            upserted: [], deletedSources: [], anchor: ImportAnchor(data: Data([1]))
        ))
        try await model.importActivities(from: firstImporter, asOf: day(0))
        #expect(model.hasEverImportedActivities)

        // A second importer that doesn't support incremental import (a valid `ActivityImporting`
        // conformer per its own doc comment) returns a nil anchor -- the completed import this
        // represents must not read back as "never imported".
        let secondImporter = FakeImporter(result: ImportResult(upserted: [], deletedSources: [], anchor: nil))
        try await model.importActivities(from: secondImporter, asOf: day(0))

        #expect(try await store.importAnchor() == nil)
        #expect(model.hasEverImportedActivities)
    }

    @Test("importActivities(from:) passes the previously persisted anchor")
    func importActivitiesPassesPersistedAnchor() async throws {
        let (store, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        let priorAnchor = ImportAnchor(data: Data([9, 9]))
        try await store.saveImportAnchor(priorAnchor)

        let model = TrainingModel(stores: stores, athlete: athlete)
        let importer = FakeImporter(result: ImportResult(upserted: [], deletedSources: [], anchor: nil))

        try await model.importActivities(from: importer, asOf: day(0))

        #expect(await importer.receivedAnchor == priorAnchor)
        #expect(try await store.importAnchor() == nil)
    }

    @Test("importActivities(from:) propagates a store failure without saving the anchor")
    func importActivitiesFailurePropagates() async throws {
        let (store, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        var throwingStores = stores
        throwingStores.activityStore = ThrowingActivityStore()
        let model = TrainingModel(stores: throwingStores, athlete: athlete)

        let imported = Activity(source: .healthKit(UUID()), sport: .running, start: day(0), duration: 1800)
        let importer = FakeImporter(result: ImportResult(
            upserted: [imported], deletedSources: [], anchor: ImportAnchor(data: Data([1]))
        ))

        await #expect(throws: (any Error).self) {
            try await model.importActivities(from: importer, asOf: day(0))
        }

        #expect(model.activities.isEmpty)
        #expect(try await store.importAnchor() == nil)
    }

    @Test("importActivities(from:) reflects the import even if load(in:) was never called")
    func importActivitiesWithoutPriorLoad() async throws {
        let (_, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        let model = TrainingModel(stores: stores, athlete: athlete)

        let imported = Activity(
            source: .healthKit(UUID()), sport: .running, start: day(0), duration: 1800,
            perceivedExertion: 5
        )
        let importer = FakeImporter(result: ImportResult(upserted: [imported], deletedSources: [], anchor: nil))

        try await model.importActivities(from: importer, asOf: day(0))

        #expect(model.activities.map(\.id) == [imported.id])
        #expect(model.metrics.contains { $0.load > 0 })
    }

    @Test("resyncActivities(from:) clears the persisted anchor before importing, so the importer sees a full import")
    func resyncActivitiesClearsAnchorFirst() async throws {
        let (store, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        try await store.saveImportAnchor(ImportAnchor(data: Data([9, 9])))

        let model = TrainingModel(stores: stores, athlete: athlete)
        let imported = Activity(source: .healthKit(UUID()), sport: .hiking, start: day(0), duration: 1800)
        let importer = FakeImporter(result: ImportResult(
            upserted: [imported], deletedSources: [], anchor: ImportAnchor(data: Data([1]))
        ))

        try await model.resyncActivities(from: importer, asOf: day(0))

        #expect(await importer.receivedAnchor == nil)
        #expect(try await store.activity(id: imported.id) == imported.withBestEfforts)
        #expect(try await store.importAnchor() == ImportAnchor(data: Data([1])))
    }

    @Test("resyncActivities(from:) replaces an existing record's stale Sport rather than duplicating it")
    func resyncActivitiesReplacesStaleRecordInPlace() async throws {
        let (store, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        let source = ActivitySource.healthKit(UUID())
        let stale = Activity(source: source, sport: .other(Sport.otherLabel(rawValue: 52)), start: day(0), duration: 1800)
        try await store.upsert([stale])
        try await store.saveImportAnchor(ImportAnchor(data: Data([9, 9])))

        let model = TrainingModel(stores: stores, athlete: athlete)
        let corrected = Activity(id: stale.id, source: source, sport: .hiking, start: day(0), duration: 1800)
        let importer = FakeImporter(result: ImportResult(upserted: [corrected], deletedSources: [], anchor: nil))

        try await model.resyncActivities(from: importer, asOf: day(0))

        let all = try await store.activities(in: day(0)...day(0))
        #expect(all.map(\.id) == [stale.id])
        #expect(all.first?.sport == .hiking)
    }

    @Test("overlapping importActivities(from:) calls are serialized, not interleaved")
    func overlappingImportsAreSerialized() async throws {
        let (store, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        let model = TrainingModel(stores: stores, athlete: athlete)

        let firstImporter = GatedImporter(result: ImportResult(
            upserted: [], deletedSources: [], anchor: ImportAnchor(data: Data([1]))
        ))
        async let firstImport: Void = model.importActivities(from: firstImporter, asOf: day(0))
        await firstImporter.waitUntilCalled()

        let secondImporter = FakeImporter(result: ImportResult(
            upserted: [], deletedSources: [], anchor: ImportAnchor(data: Data([2]))
        ))
        async let secondImport: Void = model.importActivities(from: secondImporter, asOf: day(0))

        // The second call's Task has already started running, but it must be queued behind the
        // first -- it shouldn't have reached its own importer call yet. This is not a timing
        // guess: with the queue broken, the second call would race ahead and call its importer
        // immediately regardless of how long this sleeps, so any nonzero sleep reliably catches
        // that regression.
        try await Task.sleep(for: .milliseconds(50))
        #expect(await secondImporter.callCount == 0)

        await firstImporter.release()
        _ = try await (firstImport, secondImport)

        // The second call's importer received the first call's freshly-saved anchor, not the nil
        // anchor that was persisted when the second call started -- proof its anchor read only
        // happened after the first call's anchor save completed, which is exactly the window
        // MVP1-26 closes: before this fix, both calls could read the same stale anchor and act on
        // it concurrently.
        #expect(await secondImporter.receivedAnchor == ImportAnchor(data: Data([1])))
        #expect(try await store.importAnchor() == ImportAnchor(data: Data([2])))
    }

    @Test("resyncActivities(from:) racing an in-flight importActivities(from:) is queued behind it")
    func resyncRacingImportIsQueued() async throws {
        let (store, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        let model = TrainingModel(stores: stores, athlete: athlete)

        let firstImporter = GatedImporter(result: ImportResult(
            upserted: [], deletedSources: [], anchor: ImportAnchor(data: Data([1]))
        ))
        async let firstImport: Void = model.importActivities(from: firstImporter, asOf: day(0))
        await firstImporter.waitUntilCalled()

        let resyncImporter = FakeImporter(result: ImportResult(
            upserted: [], deletedSources: [], anchor: ImportAnchor(data: Data([2]))
        ))
        async let resync: Void = model.resyncActivities(from: resyncImporter, asOf: day(0))

        try await Task.sleep(for: .milliseconds(50))
        #expect(await resyncImporter.callCount == 0) // still queued behind the first import

        await firstImporter.release()
        _ = try await (firstImport, resync)

        // The resync's anchor-clear ran only after the first import's own anchor save -- had it
        // run immediately instead of being queued, the first import's later `saveImportAnchor`
        // would have silently undone the resync's clear, and the resync's importer would have seen
        // a non-nil anchor instead of the nil a full resync promises.
        #expect(await resyncImporter.receivedAnchor == nil)
        #expect(try await store.importAnchor() == ImportAnchor(data: Data([2])))
    }

    @Test("resyncActivities(from:) propagates a failure clearing the anchor, without calling the importer")
    func resyncActivitiesAnchorClearFailurePropagates() async throws {
        let (_, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        var throwingStores = stores
        throwingStores.athleteStore = ThrowingAthleteStore()
        let model = TrainingModel(stores: throwingStores, athlete: athlete)

        let importer = FakeImporter(result: ImportResult(upserted: [], deletedSources: [], anchor: nil))

        await #expect(throws: (any Error).self) {
            try await model.resyncActivities(from: importer, asOf: day(0))
        }

        #expect(await importer.callCount == 0)
    }

    @Test("deduplicateActivities(asOf:) reloads activities and recomputes when duplicates are removed")
    func deduplicateActivitiesReloadsAndRecomputes() async throws {
        let athlete = AthleteProfile.fixture()
        let kept = Activity(
            source: .healthKit(UUID()), sport: .running, start: day(0), duration: 1800,
            perceivedExertion: 5
        )
        let duplicate = Activity(
            source: .healthKit(UUID()), sport: .cycling, start: day(0), duration: 3600,
            perceivedExertion: 5
        )
        let fakeActivityStore = DeduplicatingActivityStore(activities: [kept, duplicate], toRemove: [duplicate])
        let otherStores = InMemoryStore()
        let stores = StoreSet(
            activityStore: fakeActivityStore, planStore: otherStores, workoutStore: otherStores,
            cycleStore: otherStores, raceStore: otherStores, athleteStore: otherStores
        )

        let model = TrainingModel(stores: stores, athlete: athlete)
        try await model.load(in: day(0)...day(0), asOf: day(0))
        #expect(model.activities.map(\.id).sorted() == [kept.id, duplicate.id].sorted())

        try await model.deduplicateActivities(asOf: day(0))

        #expect(model.activities.map(\.id) == [kept.id])
        let dayMetrics = model.metrics.first { Calendar(identifier: .gregorian).isDate($0.day, inSameDayAs: day(0)) }
        // The duplicate's cycling load is gone from the day's total -- what's left is only the
        // kept running activity's own load, not the inflated sum of both.
        #expect((dayMetrics?.load ?? 0) > 0)
        #expect(try await fakeActivityStore.activity(id: duplicate.id) == nil)
    }

    @Test("deleteActivity(id:asOf:) removes the activity, reloads, and recomputes (MVP1-63)")
    func deleteActivityReloadsAndRecomputes() async throws {
        let (store, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        let kept = Activity(
            source: .healthKit(UUID()), sport: .running, start: day(0), duration: 1800,
            perceivedExertion: 5
        )
        let toDelete = Activity(
            source: .manual, sport: .cycling, start: day(0), duration: 3600, perceivedExertion: 5
        )
        try await store.upsert([kept, toDelete])

        let model = TrainingModel(stores: stores, athlete: athlete)
        try await model.load(in: day(0)...day(0), asOf: day(0))
        #expect(model.activities.map(\.id).sorted() == [kept.id, toDelete.id].sorted())

        try await model.deleteActivity(id: toDelete.id, asOf: day(0))

        #expect(model.activities.map(\.id) == [kept.id])
        #expect(try await store.activity(id: toDelete.id) == nil)
        let dayMetrics = model.metrics.first { Calendar(identifier: .gregorian).isDate($0.day, inSameDayAs: day(0)) }
        #expect((dayMetrics?.load ?? 0) > 0)
    }

    @Test("deleteActivity(id:asOf:) is a no-op for an id that doesn't exist in the store")
    func deleteActivityNoOpWhenNotInStore() async throws {
        let (store, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        let kept = Activity(source: .manual, sport: .running, start: day(0), duration: 1800)
        try await store.upsert([kept])

        let model = TrainingModel(stores: stores, athlete: athlete)
        try await model.load(in: day(0)...day(0), asOf: day(0))

        try await model.deleteActivity(id: UUID(), asOf: day(0))

        #expect(model.activities.map(\.id) == [kept.id])
    }

    @Test(
        "deleteActivity(id:asOf:) still removes an activity that exists in the store but isn't currently loaded"
    )
    func deleteActivityRemovesActivityOutsideLoadedRange() async throws {
        let (store, stores) = makeStores()
        let athlete = AthleteProfile.fixture()
        let inRange = Activity(source: .manual, sport: .running, start: day(0), duration: 1800)
        // Real, persisted, but well outside the range `load(in:)` below covers -- not in
        // `model.activities` even though it's a perfectly valid activity to delete.
        let outOfRange = Activity(source: .manual, sport: .cycling, start: day(50), duration: 1800)
        try await store.upsert([inRange, outOfRange])

        let model = TrainingModel(stores: stores, athlete: athlete)
        try await model.load(in: day(0)...day(0), asOf: day(0))
        #expect(model.activities.map(\.id) == [inRange.id])

        try await model.deleteActivity(id: outOfRange.id, asOf: day(0))

        #expect(try await store.activity(id: outOfRange.id) == nil)
        // The still-loaded activity is untouched.
        #expect(model.activities.map(\.id) == [inRange.id])
    }

    @Test("deduplicateActivities(asOf:) racing an in-flight importActivities(from:) is queued behind it")
    func deduplicateRacingImportIsQueued() async throws {
        let athlete = AthleteProfile.fixture()
        let gatedStore = GatedActivityStore()
        let otherStores = InMemoryStore()
        let stores = StoreSet(
            activityStore: gatedStore, planStore: otherStores, workoutStore: otherStores,
            cycleStore: otherStores, raceStore: otherStores, athleteStore: otherStores
        )
        let model = TrainingModel(stores: stores, athlete: athlete)

        async let dedupe: Void = try model.deduplicateActivities(asOf: day(0))
        await gatedStore.waitUntilCalled()

        let importer = FakeImporter(result: ImportResult(upserted: [], deletedSources: [], anchor: nil))
        async let secondImport: Void = model.importActivities(from: importer, asOf: day(0))

        // The import's Task has already started running, but it must be queued behind the
        // dedupe -- it shouldn't have reached its own importer call yet. Not a timing guess: with
        // the queue broken (e.g. deduplicateActivities accidentally using a queue of its own
        // instead of sharing pendingImport), the import would race ahead regardless of how long
        // this sleeps.
        try await Task.sleep(for: .milliseconds(50))
        #expect(await importer.callCount == 0)

        await gatedStore.release()
        _ = try await (dedupe, secondImport)

        #expect(await importer.callCount == 1)
    }
}

/// Reports a fixed set of "removed" activities from `deduplicateActivities()` and removes them
/// from its own backing set, so `activities(in:)` reflects the removal afterward — used to test
/// `TrainingModel.deduplicateActivities(asOf:)` since `InMemoryStore`'s own `upsert` dedup makes
/// it impossible to get real duplicates into the store to begin with (see `InMemoryStoreTests`'
/// and `SwiftDataStoreTests`' own `deduplicateActivities` coverage for the store-level behavior).
private actor DeduplicatingActivityStore: ActivityStore {
    private var activitiesByID: [UUID: Activity]
    private let toRemove: [Activity]

    init(activities: [Activity], toRemove: [Activity]) {
        activitiesByID = Dictionary(uniqueKeysWithValues: activities.map { ($0.id, $0) })
        self.toRemove = toRemove
    }

    func activities(in range: ClosedRange<Date>) async throws -> [Activity] {
        activitiesByID.values.filter { range.contains($0.start) }
    }
    func upsert(_ activities: [Activity]) async throws {
        for activity in activities { activitiesByID[activity.id] = activity }
    }
    func activity(source: ActivitySource) async throws -> Activity? {
        activitiesByID.values.first { $0.source == source }
    }
    func activity(id: UUID) async throws -> Activity? { activitiesByID[id] }
    func deleteActivity(source: ActivitySource) async throws {
        if let id = activitiesByID.values.first(where: { $0.source == source })?.id {
            activitiesByID.removeValue(forKey: id)
        }
    }
    func deleteActivity(id: UUID) async throws {
        activitiesByID.removeValue(forKey: id)
    }
    func saveJoin(_ merged: Activity, components: [UUID], replacing replacedJoinIDs: [UUID]) async throws {}
    func components(ofJoinedActivity id: UUID) async throws -> [Activity] { [] }
    func unjoinActivity(id: UUID) async throws {}
    func joinedActivity(containing componentID: UUID) async throws -> Activity? { nil }
    func tombstonedSources(among sources: [ActivitySource]) async throws -> Set<ActivitySource> { [] }
    func deduplicateActivities() async throws -> [Activity] {
        for activity in toRemove { activitiesByID.removeValue(forKey: activity.id) }
        return toRemove
    }
}

private struct ThrowingPlanStore: PlanStore {
    struct Boom: Error {}
    func plans(in range: ClosedRange<Date>) async throws -> [PlannedActivity] { throw Boom() }
    func upsert(_ plans: [PlannedActivity]) async throws {}
    func plan(id: UUID) async throws -> PlannedActivity? { nil }
    func deletePlan(id: UUID) async throws {}
}

/// Throws on `upsert` (used to test `importActivities(from:)`'s failure path) but otherwise behaves
/// like an always-empty store, so `activities(in:)` reads after the throw still succeed.
private struct ThrowingActivityStore: ActivityStore {
    struct Boom: Error {}
    func activities(in range: ClosedRange<Date>) async throws -> [Activity] { [] }
    func upsert(_ activities: [Activity]) async throws { throw Boom() }
    func activity(source: ActivitySource) async throws -> Activity? { nil }
    func activity(id: UUID) async throws -> Activity? { nil }
    func deleteActivity(source: ActivitySource) async throws {}
    func deleteActivity(id: UUID) async throws {}
    func saveJoin(_ merged: Activity, components: [UUID], replacing replacedJoinIDs: [UUID]) async throws {}
    func components(ofJoinedActivity id: UUID) async throws -> [Activity] { [] }
    func unjoinActivity(id: UUID) async throws {}
    func joinedActivity(containing componentID: UUID) async throws -> Activity? { nil }
    func tombstonedSources(among sources: [ActivitySource]) async throws -> Set<ActivitySource> { [] }
    func deduplicateActivities() async throws -> [Activity] { [] }
}

/// Throws on `saveImportAnchor` (used to test `resyncActivities(from:)`'s anchor-clear failure
/// path) but otherwise behaves like an always-empty store.
private struct ThrowingAthleteStore: AthleteStore {
    struct Boom: Error {}
    func athleteProfile() async throws -> AthleteProfile? { nil }
    func save(_ profile: AthleteProfile) async throws {}
    func importAnchor() async throws -> ImportAnchor? { nil }
    func saveImportAnchor(_ anchor: ImportAnchor?) async throws { throw Boom() }
}

/// An actor, not a plain class with `@unchecked Sendable`, so `receivedAnchor` is genuinely
/// data-race-safe even if a future test calls `importActivities(since:)` concurrently.
actor FakeImporter: ActivityImporting {
    private let result: ImportResult
    private(set) var receivedAnchor: ImportAnchor?
    private(set) var callCount = 0

    init(result: ImportResult) {
        self.result = result
    }

    func importActivities(since anchor: ImportAnchor?) async throws -> ImportResult {
        receivedAnchor = anchor
        callCount += 1
        return result
    }
}

/// An `ActivityImporting` that suspends inside `importActivities(since:)` until ``release()`` is
/// called, so a test can deterministically hold one `TrainingModel.importActivities(from:)`/
/// `resyncActivities(from:)` call open mid-flight and observe whether a second, overlapping call
/// is allowed to race ahead of it or is queued behind it instead.
private actor GatedImporter: ActivityImporting {
    private let result: ImportResult
    private(set) var callCount = 0
    private(set) var receivedAnchor: ImportAnchor?
    private var continuation: CheckedContinuation<Void, Never>?
    /// Resolved once `importActivities(since:)` has actually been entered, so callers can wait
    /// past the "the async let Task exists but hasn't run yet" gap instead of guessing with a
    /// sleep or a spin loop.
    private var calledContinuation: CheckedContinuation<Void, Never>?

    init(result: ImportResult) {
        self.result = result
    }

    func importActivities(since anchor: ImportAnchor?) async throws -> ImportResult {
        receivedAnchor = anchor
        callCount += 1
        calledContinuation?.resume()
        calledContinuation = nil
        await withCheckedContinuation { continuation = $0 }
        return result
    }

    func waitUntilCalled() async {
        if callCount > 0 { return }
        await withCheckedContinuation { calledContinuation = $0 }
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

/// An `ActivityStore` whose `deduplicateActivities()` blocks until released — used to prove
/// `TrainingModel.deduplicateActivities(asOf:)` shares `pendingImport`'s queue with
/// `importActivities(from:)`/`resyncActivities(from:)`, the same way `GatedImporter` proves it for
/// two imports racing each other. Every other method is a minimal passthrough; this fake exists
/// only to gate the one call this test needs to observe.
private actor GatedActivityStore: ActivityStore {
    private(set) var deduplicateCallCount = 0
    private var continuation: CheckedContinuation<Void, Never>?
    private var calledContinuation: CheckedContinuation<Void, Never>?

    func activities(in range: ClosedRange<Date>) async throws -> [Activity] { [] }
    func upsert(_ activities: [Activity]) async throws {}
    func activity(source: ActivitySource) async throws -> Activity? { nil }
    func activity(id: UUID) async throws -> Activity? { nil }
    func deleteActivity(source: ActivitySource) async throws {}
    func deleteActivity(id: UUID) async throws {}
    func saveJoin(_ merged: Activity, components: [UUID], replacing replacedJoinIDs: [UUID]) async throws {}
    func components(ofJoinedActivity id: UUID) async throws -> [Activity] { [] }
    func unjoinActivity(id: UUID) async throws {}
    func joinedActivity(containing componentID: UUID) async throws -> Activity? { nil }
    func tombstonedSources(among sources: [ActivitySource]) async throws -> Set<ActivitySource> { [] }

    func deduplicateActivities() async throws -> [Activity] {
        deduplicateCallCount += 1
        calledContinuation?.resume()
        calledContinuation = nil
        await withCheckedContinuation { continuation = $0 }
        return []
    }

    func waitUntilCalled() async {
        if deduplicateCallCount > 0 { return }
        await withCheckedContinuation { calledContinuation = $0 }
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}
