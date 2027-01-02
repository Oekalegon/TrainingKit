import Foundation
import Testing
import TrainingCore
@testable import TrainingTools

@Suite("Plan and statistics read tools (KIT-15)")
struct PlanReadToolsTests {
    private let today = Date(timeIntervalSince1970: 1_766_232_000)  // 2025-12-20T12:00:00Z

    private func day(_ offset: Int, hour: Int = 8) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: today))!.addingTimeInterval(Double(hour) * 3_600)
    }

    private struct World {
        var context: ToolContext
        var store: InMemoryStore
        var easy: StructuredWorkout
        var long: StructuredWorkout
    }

    private func makeWorld() async throws -> World {
        let store = InMemoryStore()
        let athlete = AthleteProfile.fixture()
        try await store.save(athlete)
        let easy = StructuredWorkout(name: "Easy 45", sport: .running, blocks: [], sessionType: .easy)
        let long = StructuredWorkout(name: "Long run", sport: .running, blocks: [], sessionType: .long)
        try await store.upsert([easy, long])
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store, athleteStore: store,
            trainingPlanStore: store)
        let context = ToolContext(stores: stores, sandbox: try await PlanSandbox(snapshotOf: stores), today: today, athlete: athlete)
        return World(context: context, store: store, easy: easy, long: long)
    }

    private func activity(_ offset: Int, load: Double = 50) -> Activity {
        var activity = Activity(source: .manual, sport: .running, start: day(offset), duration: 3_000)
        activity.importedLoad = load
        activity.distanceMeters = 8_000
        return activity
    }

    @Test("planned activities are listed oldest first with their workout, and completion shows")
    func planned() async throws {
        let world = try await makeWorld()
        let done = UUID()
        try await world.store.upsert([
            PlannedActivity(workoutID: world.long.id, date: day(3)),
            PlannedActivity(workoutID: world.easy.id, date: day(1), expectedLoadOverride: 40),
            PlannedActivity(workoutID: world.easy.id, date: day(-2), completedActivityID: done),
            PlannedActivity(workoutID: UUID(), date: day(2)),
        ])
        let output = try await ListPlannedActivitiesTool().run(.init(from: "2025-12-15", to: "2025-12-30"), context: world.context)
        #expect(output.planned.map(\.date) == ["2025-12-18", "2025-12-21", "2025-12-22", "2025-12-23"])
        #expect(output.planned[0].isCompleted && !output.planned[1].isCompleted)
        #expect(output.planned[1].workoutName == "Easy 45" && output.planned[1].sessionType == "easy" && output.planned[1].expectedLoadOverride == 40)
        #expect(output.planned[2].workoutName == nil, "a workout missing from the library is reported, not hidden")
        #expect(output.planned[3].sessionType == "long")
    }

    @Test("a plan that is not active is left out, except what was completed")
    func inactivePlan() async throws {
        let world = try await makeWorld()
        let plan = TrainingPlan(name: "Old", status: .archived)
        try await world.store.upsertTrainingPlan(plan, cancelingActivePlanOn: nil)
        try await world.store.upsert([
            PlannedActivity(workoutID: world.easy.id, date: day(1), planID: plan.id),
            PlannedActivity(workoutID: world.easy.id, date: day(2)),
        ])
        let output = try await ListPlannedActivitiesTool().run(.init(from: "2025-12-20", to: "2025-12-30"), context: world.context)
        #expect(output.planned.map(\.date) == ["2025-12-22"])
    }

    @Test("races and cycles come with stable names and day strings")
    func racesAndCycles() async throws {
        let world = try await makeWorld()
        let race = Race(name: "Marathon", date: day(40), priority: .primary, distanceMeters: 42_195)
        try await world.store.upsert([race])
        let macro = TrainingCycle(level: .macro, phase: .build, name: "Build", dateRange: day(0)...day(60), targetRaceID: race.id)
        let micro = TrainingCycle(
            level: .micro, phase: .build, loadRole: .recovery, name: "Week 3", dateRange: day(7)...day(13), parentID: macro.id)
        try await world.store.upsert([macro, micro])
        let races = try await ListRacesTool().run(.init(from: "2025-12-20", to: "2026-03-01"), context: world.context)
        #expect(races.races.map(\.name) == ["Marathon"] && races.races[0].priority == "primary" && races.races[0].date == "2026-01-29")
        let cycles = try await ListCyclesTool().run(.init(from: "2025-12-20", to: "2026-03-01"), context: world.context)
        #expect(cycles.cycles.map(\.level) == ["macro", "micro"])
        #expect(cycles.cycles[1].loadRole == "recovery" && cycles.cycles[1].parentID == macro.id && cycles.cycles[0].targetRaceID == race.id)
        #expect(cycles.cycles[0].loadRole == nil)
        let none = try await ListRacesTool().run(.init(from: "2025-01-01", to: "2025-01-31"), context: world.context)
        #expect(none.races.isEmpty)
    }

    @Test("the workout library lists by name and filters by sport")
    func workouts() async throws {
        let world = try await makeWorld()
        try await world.store.upsert([StructuredWorkout(name: "Spin", sport: .cycling, blocks: [])])
        let all = try await ListWorkoutsTool().run(.init(), context: world.context)
        #expect(all.workouts.map(\.name) == ["Easy 45", "Long run", "Spin"] && all.workouts[1].isLongRun)
        let cycling = try await ListWorkoutsTool().run(.init(sport: "cycling"), context: world.context)
        #expect(cycling.workouts.map(\.name) == ["Spin"])
        await #expect(throws: ListActivitiesTool.UnknownSport.self) { try await ListWorkoutsTool().run(.init(sport: "curling"), context: world.context) }
    }

    @Test("period stats total what was done, split by sport, and say when plans are included")
    func periodStats() async throws {
        let world = try await makeWorld()
        try await world.store.upsert([activity(-1, load: 60), activity(-3, load: 40), activity(-20, load: 99)])
        let past = try await GetPeriodStatsTool().run(.init(from: "2025-12-14", to: "2025-12-20"), context: world.context)
        #expect(past.activityCount == 2 && abs(past.load - 100) < 1e-9 && !past.includesPlanned)
        #expect(past.distanceMeters == 16_000 && past.durationSeconds == 6_000)
        #expect(past.bySport.map(\.sport) == ["running"] && past.bySport[0].activityCount == 2)
        #expect(past.longestActivityDistanceMeters == 8_000 && past.bySport[0].longestActivityDistanceMeters == 8_000)
        try await world.store.upsert([PlannedActivity(workoutID: world.easy.id, date: day(2))])
        let future = try await GetPeriodStatsTool().run(.init(from: "2025-12-14", to: "2025-12-28"), context: world.context)
        #expect(future.includesPlanned && future.notes.contains { $0.contains("planned") })
        let empty = try await GetPeriodStatsTool().run(.init(from: "2024-01-01", to: "2024-01-07"), context: world.context)
        #expect(empty.activityCount == 0 && empty.load == 0 && empty.easyShare == nil)
        _ = try JSONEncoder().encode(empty)
        await #expect(throws: GetFitnessMetricsTool.RangeTooLong.self) {
            try await GetPeriodStatsTool().run(.init(from: "2020-01-01", to: "2025-12-20"), context: world.context)
        }
    }

    @Test("cycle stats nest the cycles with totals, fitness and comparisons (KIT-27)")
    func cycleStats() async throws {
        let world = try await makeWorld()
        try await world.store.upsert((1...60).map { activity(-$0, load: 50) } + [activity(0, load: 50)])
        let macro = TrainingCycle(level: .macro, phase: .build, name: "Build", dateRange: day(-13, hour: 0)...day(7, hour: 0))
        let weeks = [(-13, MicroLoadRole.build), (-6, .build), (1, .recovery)].map { offset, role in
            TrainingCycle(
                level: .micro, phase: .build, loadRole: role, name: "Week \(offset)",
                dateRange: day(offset, hour: 0)...day(offset + 6, hour: 0), parentID: macro.id)
        }
        try await world.store.upsert([macro] + weeks)
        try await world.store.upsert([PlannedActivity(workoutID: world.easy.id, date: day(2), expectedLoadOverride: 30)])

        let output = try await GetCycleStatsTool().run(.init(), context: world.context)
        let root = try #require(output.cycles.first)
        #expect(output.cycles.count == 1 && !output.truncated && root.id == macro.id && root.includesPlanned)
        #expect(abs(root.load - 730) < 1e-9 && root.activityCount == 15 && root.bySport?.count == 1)
        #expect(root.bySport?.first?.longestActivityDistanceMeters == 8_000)
        #expect(root.children.map(\.id) == weeks.map(\.id) && root.children[0].bySport == nil)
        #expect(root.changeVsPrevious == nil && root.children[0].changeVsPrevious == nil)
        #expect(root.children[1].changeVsSamePhase?.loadFraction == 0)
        #expect(root.children[2].changeVsPrevious?.loadFraction == -0.914)
        #expect(root.children[2].changeVsSamePhase == nil, "no earlier recovery week")
        let fitness = try #require(root.children[1].fitness)
        #expect(fitness.daysCovered == 7 && fitness.ctlGain > 0 && fitness.ctlStart == root.children[0].fitness?.ctlEnd)
        let zones = fitness.daysInTSBZone
        #expect([zones.injuryRisk, zones.training, zones.recovery, zones.race, zones.detraining].compactMap(\.self).reduce(0, +) == 7)
        #expect(fitness.meanTSB >= fitness.minTSB && fitness.endTSB >= fitness.minTSB)
        #expect(root.fitness?.formCheck == nil, "a macro has no load role")
        let check = try #require(root.children[1].fitness?.formCheck)
        #expect(check.day == root.children[1].to && check.tsb == fitness.endTSB && check.aimedZone == "training")
        #expect(check.matches == (check.reachedZone == "training"))

        let one = try await GetCycleStatsTool().run(.init(cycleID: weeks[1].id.uuidString), context: world.context)
        #expect(one.cycles.map(\.id) == [weeks[1].id] && one.cycles[0].changeVsPrevious != nil && one.cycles[0].bySport != nil)
        await #expect(throws: GetCycleStatsTool.UnknownCycle.self) {
            try await GetCycleStatsTool().run(.init(cycleID: UUID().uuidString), context: world.context)
        }
    }

    @Test("cycle stats give no change from an empty cycle and say when fitness stops short (KIT-27)")
    func cycleStatsFromNothing() async throws {
        let world = try await makeWorld()
        try await world.store.upsert([activity(-2, load: 50)])
        let weeks = [-13, -6].map {
            TrainingCycle(level: .micro, phase: .base, name: "W\($0)", dateRange: day($0, hour: 0)...day($0 + 6, hour: 0))
        }
        try await world.store.upsert(weeks)
        let output = try await GetCycleStatsTool().run(.init(cycleID: weeks[1].id.uuidString), context: world.context)
        let change = try #require(output.cycles.first?.changeVsPrevious)
        #expect(change.loadFraction == nil && change.durationFraction == nil && change.distanceFraction == nil)
        let later = TrainingCycle(level: .micro, phase: .base, name: "Now", dateRange: day(1, hour: 0)...day(7, hour: 0))
        try await world.store.upsert([later])
        try await world.store.upsert([PlannedActivity(workoutID: world.easy.id, date: day(2), expectedLoadOverride: 30)])
        let short = try await GetCycleStatsTool().run(.init(cycleID: later.id.uuidString), context: world.context)
        #expect(short.cycles.first?.fitness?.daysCovered == 2 && short.notes.contains { $0.contains("daysCovered") })
    }

    @Test("cycle stats leave out the deepest level of a very long plan, and say so")
    func longCycleStats() async throws {
        let world = try await makeWorld()
        let empty = try await GetCycleStatsTool().run(.init(), context: world.context)
        #expect(empty.cycles.isEmpty && empty.notes.count == 1)
        let macro = TrainingCycle(level: .macro, phase: .base, name: "Base", dateRange: day(1, hour: 0)...day(700, hour: 0))
        let weeks = (0..<GetCycleStatsTool.maximumCycles).map {
            TrainingCycle(
                level: .micro, phase: .base, name: "W\($0)", dateRange: day($0 * 7 + 1, hour: 0)...day($0 * 7 + 7, hour: 0),
                parentID: macro.id)
        }
        try await world.store.upsert([macro] + weeks)
        let output = try await GetCycleStatsTool().run(.init(), context: world.context)
        #expect(output.truncated && output.cycles.map(\.id) == [macro.id] && output.cycles[0].children.isEmpty)
        #expect(output.notes.contains { $0.contains("next one") })
    }

    @Test("evaluating a plan reports findings in the range only, and a past range works")
    func evaluate() async throws {
        let world = try await makeWorld()
        try await world.store.upsert((1...80).map { activity(-$0, load: 70) })
        // A hard block ahead: many long planned days in a row.
        try await world.store.upsert((0..<10).map { PlannedActivity(workoutID: world.long.id, date: day($0 + 1), expectedLoadOverride: 400) })
        let output = try await EvaluatePlanTool().run(.init(from: "2025-12-21", to: "2026-01-20"), context: world.context)
        #expect(!output.findings.isEmpty, "a block of 400-load days should trip a rule")
        #expect(output.findings.allSatisfy { $0.day >= "2025-12-21" && $0.day <= "2026-01-20" })
        #expect(output.findings.map(\.day) == output.findings.map(\.day).sorted())
        #expect(Set(output.findings.map(\.severity)).isSubset(of: ["info", "warning", "risk"]))
        #expect(output.daysProjected > 0 && !output.notes.contains { $0.contains("nothing was checked") })
        let past = try await EvaluatePlanTool().run(.init(from: "2020-01-01", to: "2020-02-01"), context: world.context)
        #expect(past.findings.isEmpty && past.isAcceptable)
        #expect(past.daysProjected == 0 && past.notes.first?.contains("nothing was checked") == true)
        _ = try JSONEncoder().encode(output)
    }

    @Test("evaluate_plan reports a planned run on a day the athlete can't run")
    func weekdayPreference() async throws {
        let world = try await makeWorld()
        var athlete = world.context.athlete
        athlete.runAvailability = RunAvailability(slots: [.monday: [.morning]])
        try await world.store.save(athlete)
        // 2025-12-23 is a Tuesday.
        try await world.store.upsert([PlannedActivity(workoutID: world.easy.id, date: day(3))])
        let context = ToolContext(stores: world.context.stores, sandbox: world.context.sandbox, today: today, athlete: athlete)
        let output = try await EvaluatePlanTool().run(.init(from: "2025-12-21", to: "2025-12-31"), context: context)
        let found = output.findings.filter { $0.rule == "weekday_preference" }
        #expect(found.map(\.day) == ["2025-12-23"] && found.first?.subject == "unavailableDay")
    }

    @Test("case names are snake_case and carry no associated values")
    func names() {
        #expect(ToolNames.snake(PlanRule.raceDayTSB) == "race_day_tsb")
        #expect(ToolNames.snake(PlanRule.hardSessionsPerMicro) == "hard_sessions_per_micro")
        #expect(ToolNames.snake(WorkoutPurpose.maxHRTest) == "max_hr_test")
        #expect(ToolNames.snake(WorkoutPurpose.timeTrial3K) == "time_trial3k")
        for purpose in WorkoutPurpose.allCases { #expect(!ToolNames.snake(purpose).contains("(")) }
        for type in SessionType.allCases { #expect(!ToolNames.snake(type).contains("(")) }
        for priority in RacePriority.allCases { #expect(!ToolNames.snake(priority).contains("(")) }
        for role in MicroLoadRole.allCases { #expect(!ToolNames.snake(role).contains("(")) }
        for level in [CycleLevel.macro, .meso, .micro] { #expect(!ToolNames.snake(level).contains("(")) }
        for severity in [Severity.info, .warning, .risk] { #expect(!ToolNames.snake(severity).contains("(")) }
    }

    @Test("all the read tools are registered, none mutates, and the schemas are unique")
    func registry() {
        let schemas = ToolRegistry.trainingReadTools().schemas()
        #expect(schemas.map(\.name) == [
            "compare_periods", "evaluate_plan", "explain_metric", "get_activity", "get_athlete_profile", "get_course", "get_cycle_stats", "get_fitness_metrics",
            "get_load_status", "get_period_stats", "get_workout", "list_activities", "list_courses", "list_cycles", "list_planned_activities", "list_races",
            "list_workouts",
        ])
        #expect(schemas.allSatisfy { !$0.isMutating } && Set(schemas.map(\.name)).count == schemas.count)
    }

    @Test("a plan on a late UTC evening is the next day for an athlete in Auckland")
    func planTimeZone() async throws {
        let base = try await makeWorld()
        var athlete = base.context.athlete
        athlete.timeZone = TimeZone(identifier: "Pacific/Auckland")!
        let context = ToolContext(stores: base.context.stores, sandbox: base.context.sandbox, today: today, athlete: athlete)
        let world = World(context: context, store: base.store, easy: base.easy, long: base.long)
        // 22:00 UTC on 21 December is 11:00 on the 22nd in Auckland (UTC+13).
        try await world.store.upsert([PlannedActivity(workoutID: world.easy.id, date: day(1, hour: 22))])
        let planned = try await ListPlannedActivitiesTool().run(.init(from: "2025-12-22", to: "2025-12-22"), context: world.context)
        #expect(planned.planned.map(\.date) == ["2025-12-22"])
        let missing = try await ListPlannedActivitiesTool().run(.init(from: "2025-12-21", to: "2025-12-21"), context: world.context)
        #expect(missing.planned.isEmpty)
    }

    @Test("lists past their cap say so, and keep the earliest")
    func caps() async throws {
        let world = try await makeWorld()
        let races = (0..<(ListRacesTool.maximumItems + 5)).map {
            Race(name: "R\($0)", date: day($0 % 300 + 1), priority: .tertiary, distanceMeters: 5_000)
        }
        try await world.store.upsert(races)
        let output = try await ListRacesTool().run(.init(from: "2025-12-21", to: "2027-01-01"), context: world.context)
        #expect(output.races.count == ListRacesTool.maximumItems && output.truncated)
        let plans = (0..<(ListPlannedActivitiesTool.maximumItems + 5)).map { PlannedActivity(workoutID: world.easy.id, date: day($0 % 200 + 1)) }
        try await world.store.upsert(plans)
        let planned = try await ListPlannedActivitiesTool().run(.init(from: "2025-12-21", to: "2027-01-01"), context: world.context)
        #expect(planned.planned.count == ListPlannedActivitiesTool.defaultItems && planned.truncated)
        #expect(planned.planned.map(\.date) == planned.planned.map(\.date).sorted())
    }

    @Test("a long list comes in pages that together hold every item once (KIT-23)")
    func pages() async throws {
        let world = try await makeWorld()
        try await world.store.upsert((1...7).map { Race(name: "R\($0)", date: day($0), priority: .tertiary, distanceMeters: 5_000) })
        var names: [String] = []
        var offset: Int? = 0
        while let next = offset {
            let page = try await ListRacesTool().run(.init(from: "2025-12-21", to: "2025-12-31", limit: 3, offset: next), context: world.context)
            #expect(page.matched == 7 && page.truncated == (page.nextOffset != nil))
            names += page.races.map(\.name)
            offset = page.nextOffset
        }
        #expect(names == (1...7).map { "R\($0)" })
        let past = try await ListRacesTool().run(.init(from: "2025-12-21", to: "2025-12-31", offset: 50), context: world.context)
        #expect(past.races.isEmpty && !past.truncated && past.nextOffset == nil)
    }

    @Test("items that tie in date or name are not repeated or lost between pages (KIT-23)")
    func tiedPages() async throws {
        let world = try await makeWorld()
        try await world.store.upsert((1...5).map { _ in Race(name: "R", date: day(1), priority: .tertiary, distanceMeters: 5_000) })
        try await world.store.upsert((1...5).map { _ in PlannedActivity(workoutID: world.easy.id, date: day(1)) })
        try await world.store.upsert((1...5).map { _ in StructuredWorkout(name: "Same", sport: .running, blocks: []) })
        try await world.store.upsert((1...5).map { _ in activity(-1) })
        var ids: [String: [UUID]] = [:]
        for offset in 0..<20 {
            let races = try await ListRacesTool().run(.init(from: "2025-12-01", to: "2025-12-31", limit: 1, offset: offset), context: world.context)
            let plans = try await ListPlannedActivitiesTool().run(.init(from: "2025-12-01", to: "2025-12-31", limit: 1, offset: offset), context: world.context)
            let workouts = try await ListWorkoutsTool().run(.init(limit: 1, offset: offset), context: world.context)
            let done = try await ListActivitiesTool().run(.init(from: "2025-12-01", to: "2025-12-31", limit: 1, offset: offset), context: world.context)
            ids["races", default: []] += races.races.map(\.id)
            ids["plans", default: []] += plans.planned.map(\.id)
            ids["workouts", default: []] += workouts.workouts.map(\.id)
            ids["activities", default: []] += done.activities.map(\.id)
        }
        #expect(ids.mapValues(\.count) == ["races": 5, "plans": 5, "workouts": 7, "activities": 5])
        #expect(ids.values.allSatisfy { Set($0).count == $0.count })
    }

    @Test("a page's limit and offset are moved into range")
    func pageBounds() {
        let all = Array(1...250)
        #expect(ToolPage(all, offset: -5, limit: 0, default: 100, maximum: 100).items == [1])
        #expect(ToolPage(all, offset: nil, limit: 1_000, default: 50, maximum: 100).nextOffset == 100)
        #expect(ToolPage(all, offset: Int.max, limit: Int.max, default: 50, maximum: 100).items.isEmpty)
    }

    @Test("a race in the plan's range is checked on its day")
    func raceDay() async throws {
        let world = try await makeWorld()
        try await world.store.upsert((1...120).map { activity(-$0, load: 120) })
        try await world.store.upsert((1...12).map { PlannedActivity(workoutID: world.long.id, date: day($0), expectedLoadOverride: 300) })
        try await world.store.upsert([Race(name: "10 km", date: day(12), priority: .primary, distanceMeters: 10_000)])
        let output = try await EvaluatePlanTool().run(.init(from: "2025-12-21", to: "2026-01-05"), context: world.context)
        #expect(output.findings.contains { $0.rule == "race_day_tsb" && $0.day == "2026-01-01" })
    }
}
