import Foundation
import Testing
import TrainingCore
@testable import TrainingTools

@Suite("simulate_plan_change (KIT-21)")
struct SimulatePlanChangeToolTests {
    private let today = Date(timeIntervalSince1970: 1_766_232_000)  // 2025-12-20T12:00:00Z

    private func day(_ offset: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: today))!
    }

    private struct World {
        var store: InMemoryStore
        var sandbox: PlanSandbox
        var context: ToolContext
        var easy: StructuredWorkout
        var next: PlannedActivity
    }

    private func makeWorld() async throws -> World {
        let store = InMemoryStore()
        let athlete = AthleteProfile.fixture()
        try await store.save(athlete)
        let easy = StructuredWorkout(
            name: "Easy 45", sport: .running,
            blocks: [WorkoutBlock(steps: [WorkoutStep(kind: .work, goal: .time(2_700), target: .heartRateZone(2))])])
        try await store.upsert([easy])
        let plan = TrainingPlan(name: "Current", status: .active, createdDate: day(-100))
        try await store.upsertTrainingPlan(plan)
        let next = PlannedActivity(workoutID: easy.id, date: day(2), expectedLoadOverride: 50, planID: plan.id)
        try await store.upsert([next])
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store,
            athleteStore: store, trainingPlanStore: store)
        let sandbox = try await PlanSandbox(snapshotOf: stores, range: day(-60)...day(200))
        return World(
            store: store, sandbox: sandbox,
            context: ToolContext(stores: stores, sandbox: sandbox, today: today, athlete: athlete), easy: easy, next: next)
    }

    @Test("without a draft or a change, both plans are the same")
    func unchanged() async throws {
        let world = try await makeWorld()
        let output = try await SimulatePlanChangeTool().run(.init(), context: world.context)
        #expect(output.from == "2025-12-20" && output.to == "2025-12-22" && output.resolution == "daily")
        #expect(output.rows.count == 3)
        #expect(output.rows.allSatisfy { $0.load == $0.approvedLoad && $0.ctl == $0.approvedCtl && $0.tsb == $0.approvedTsb })
        #expect(output.rows.map(\.load) == [0, 0, 50])
        #expect(output.findings.allSatisfy { !$0.isNew } && output.resolved.isEmpty)
        #expect(output.assumptions.first?.hasPrefix("Nothing is drafted") == true)
    }

    @Test("added and removed workouts change the tried series only, and leave the draft alone")
    func addAndRemove() async throws {
        let world = try await makeWorld()
        let output = try await SimulatePlanChangeTool().run(
            .init(
                add: [.init(date: "2025-12-21", expectedLoad: 80), .init(date: "2025-12-23", workoutID: world.easy.id)],
                remove: [world.next.id], to: "2025-12-25"),
            context: world.context)
        #expect(output.rows.count == 6, "both series reach `to`")
        #expect(output.rows[1].load == 80 && output.rows[1].approvedLoad == 0)
        #expect(output.rows[2].load == 0 && output.rows[2].approvedLoad == 50)
        #expect(output.rows[3].load > 0)
        #expect(output.rows[5].ctl > output.rows[5].approvedCtl)
        #expect(await world.sandbox.plans == [world.next])
        #expect(await world.sandbox.workouts.map(\.id) == [world.easy.id])
        #expect(!(await world.sandbox.hasChanges))
    }

    @Test("without `to`, the rows reach the last day of either plan")
    func defaultEnd() async throws {
        let world = try await makeWorld()
        let added = try await SimulatePlanChangeTool().run(
            .init(add: [.init(date: "2025-12-28", expectedLoad: 80)]), context: world.context)
        #expect(added.to == "2025-12-28" && added.rows.count == 9)
        #expect(added.rows.last?.load == 80 && added.rows.last?.approvedLoad == 0)

        let removed = try await SimulatePlanChangeTool().run(.init(remove: [world.next.id]), context: world.context)
        #expect(removed.to == "2025-12-22" && removed.rows.count == 3)
        #expect(removed.rows.last?.load == 0 && removed.rows.last?.approvedLoad == 50)
    }

    @Test("form that turns from too fresh into overtired is a new finding, and the old one resolved")
    func severityFlip() async throws {
        let world = try await makeWorld()
        // Hard training that stopped ten days ago: fresh beyond the band from today on.
        try await world.store.upsert((11...100).map {
            Activity(source: .manual, sport: .running, start: day(-$0), duration: 3_600, perceivedExertion: 4)
        })
        try await world.sandbox.refreshIfUnchanged(from: world.context.stores, range: day(-120)...day(200), races: [])
        let output = try await SimulatePlanChangeTool().run(
            .init(add: [.init(date: "2025-12-21", expectedLoad: 3_000)], to: "2025-12-22"), context: world.context)
        #expect(output.findings.contains { $0.day == "2025-12-22" && $0.rule == "tsb_band" && $0.severity == "risk" && $0.isNew })
        #expect(output.resolved.contains { $0.day == "2025-12-22" && $0.rule == "tsb_band" && $0.severity == "warning" })
    }

    @Test("a past day is refused with where to look instead")
    func pastDay() async throws {
        let world = try await makeWorld()
        await #expect {
            try await SimulatePlanChangeTool().run(.init(from: "2025-12-19"), context: world.context)
        } throws: { $0.localizedDescription.contains("get_fitness_metrics") }
    }

    @Test("the draft is what is tried")
    func draft() async throws {
        let world = try await makeWorld()
        _ = try await AddPlannedActivityTool().run(
            .init(planned: [.init(date: "2025-12-21", workoutID: world.easy.id, expectedLoad: 70)]), context: world.context)
        let output = try await SimulatePlanChangeTool().run(.init(), context: world.context)
        #expect(output.rows[1].load == 70 && output.rows[1].approvedLoad == 0)
        #expect(output.assumptions.first?.contains("drafted change") == true)
    }

    @Test("a hard block brings new findings, and weeks are summed")
    func findingsAndWeeks() async throws {
        let world = try await makeWorld()
        let entries = (1...70).map { offset in
            SimulatePlanChangeTool.Input.Entry(date: ToolDay.string(day(offset), in: TimeZone(identifier: "UTC")!), expectedLoad: 200)
        }
        let output = try await SimulatePlanChangeTool().run(.init(add: entries), context: world.context)
        #expect(output.resolution == "weekly")
        #expect(!output.isAcceptable && output.approvedIsAcceptable)
        #expect(output.findings.first?.isNew == true)
        #expect(output.findings.count <= DraftSupport.maximumFindings && output.findingCount >= output.findings.count)
        #expect(output.rows.reduce(0) { $0 + $1.daysIncluded } == 71)
        #expect(output.rows.reduce(0) { $0 + $1.load } == 70 * 200 + 50)
    }

    @Test("a range that starts after the last planned day still has rows")
    func beyondThePlan() async throws {
        let world = try await makeWorld()
        let output = try await SimulatePlanChangeTool().run(.init(from: "2026-01-10"), context: world.context)
        #expect(output.from == "2026-01-10" && output.to == "2026-01-10" && output.rows.map(\.load) == [0])
    }

    @Test("what can't be tried is refused")
    func refusals() async throws {
        let world = try await makeWorld()
        let tool = SimulatePlanChangeTool()
        for input in [
            SimulatePlanChangeTool.Input(add: [.init(date: "2025-12-19", expectedLoad: 10)]),
            .init(add: [.init(date: "2025-12-21")]),
            .init(add: [.init(date: "2025-12-21", workoutID: UUID())]),
            .init(add: [.init(date: "2025-12-21", expectedLoad: -1)]),
            .init(remove: [UUID()]),
            .init(from: "2025-12-19"),
            .init(from: "2025-12-25", to: "2025-12-21"),
            .init(to: "2027-06-01", resolution: "daily"),
            .init(resolution: "monthly"),
        ] {
            await #expect(throws: (any Error).self) { try await tool.run(input, context: world.context) }
        }
    }
}
