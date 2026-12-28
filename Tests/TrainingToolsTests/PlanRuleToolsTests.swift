import Foundation
import Testing
import TrainingCore
@testable import TrainingTools

@Suite("Long-run and paradigm rules in the tools (KIT-31)")
struct PlanRuleToolsTests {
    private let today = Date(timeIntervalSince1970: 1_766_232_000)  // 2025-12-20T12:00:00Z

    private func day(_ offset: Int, hour: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: today))!.addingTimeInterval(Double(hour) * 3_600)
    }

    private func run(_ name: String, minutes: Double, zone: Int, type: SessionType) -> StructuredWorkout {
        StructuredWorkout(
            name: name, sport: .running,
            blocks: [WorkoutBlock(steps: [WorkoutStep(kind: .work, goal: .time(minutes * 60), target: .heartRateZone(zone))])],
            sessionType: type)
    }

    /// An active plan of hard sessions on the days of `hardOn`, with a week-long micro-cycle from each of `microsFrom`.
    private func makeContext(
        paradigm: TrainingParadigm?, hardOn: [Int] = [], longOn: Int? = nil, microsFrom: [Int] = [], doneOn: [Int] = [-5]
    ) async throws -> ToolContext {
        let store = InMemoryStore()
        let athlete = AthleteProfile.fixture()
        try await store.save(athlete)
        let hard = run("Intervals", minutes: 60, zone: 4, type: .interval)
        let long = run("Long run", minutes: 150, zone: 2, type: .long)
        try await store.upsert([hard, long])
        let plan = TrainingPlan(name: "Plan", status: .active, createdDate: day(-30), paradigm: paradigm)
        let cycles = microsFrom.map {
            TrainingCycle(level: .micro, phase: .base, loadRole: .build, name: "Week", dateRange: day($0)...day($0 + 6), planID: plan.id)
        }
        var planned = hardOn.map { PlannedActivity(workoutID: hard.id, date: day($0, hour: 8), planID: plan.id) }
        if let longOn { planned.append(PlannedActivity(workoutID: long.id, date: day(longOn, hour: 8), planID: plan.id)) }
        try await store.insertTrainingPlan(plan, cycles: cycles, plannedActivities: planned)
        for offset in doneOn {
            try await store.upsert([Activity(source: .manual, sport: .running, start: day(offset, hour: 8), duration: 3_600)])
        }
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store, athleteStore: store,
            trainingPlanStore: store)
        return ToolContext(stores: stores, sandbox: try await PlanSandbox(snapshotOf: stores, range: day(-365)...day(180)), today: today, athlete: athlete)
    }

    private func evaluate(_ context: ToolContext) async throws -> EvaluatePlanTool.Output {
        try await EvaluatePlanTool().run(.init(from: "2025-12-01", to: "2026-01-20"), context: context)
    }

    @Test("a long run far beyond the runs done lately is reported, with or without a paradigm")
    func longestRun() async throws {
        let context = try await makeContext(paradigm: nil, longOn: 2)
        let output = try await evaluate(context)
        let found = output.findings.filter { $0.rule == "longest_run" }
        #expect(found.map(\.day) == ["2025-12-22"] && found.first?.severity == "risk")
        #expect(output.notes.contains { $0.contains("stores no training paradigm") })
        let drafted = await DraftSupport.assessment(context)
        #expect(drafted.findings.contains { $0.rule == "longest_run" && $0.day == "2025-12-22" })
    }

    @Test("a run done today counts for the longest run")
    func doneToday() async throws {
        let context = try await makeContext(paradigm: nil, longOn: 1, doneOn: [-5])
        try await context.stores.activityStore.upsert([Activity(source: .manual, sport: .running, start: day(0, hour: 7), duration: 9_000)])
        let output = try await evaluate(context)
        #expect(!output.findings.contains { $0.rule == "longest_run" })
    }

    @Test("a long run done today is not reported because a planned run is on the same day")
    func doneAndPlannedToday() async throws {
        let context = try await makeContext(paradigm: nil, hardOn: [0])
        try await context.stores.activityStore.upsert([Activity(source: .manual, sport: .running, start: day(0, hour: 7), duration: 9_000)])
        let output = try await evaluate(context)
        #expect(!output.findings.contains { $0.rule == "longest_run" })
    }

    @Test("a long run planned today is reported")
    func plannedToday() async throws {
        let context = try await makeContext(paradigm: nil, longOn: 0)
        let output = try await evaluate(context)
        #expect(output.findings.filter { $0.rule == "longest_run" }.map(\.day) == ["2025-12-20"])
    }

    @Test("a longer look-back in the guardrails reaches further back for done runs")
    func lookBack() async throws {
        let context = try await makeContext(paradigm: nil, longOn: 2, doneOn: [-40])
        var guardrails = PlanGuardrails()
        let engine = DefaultSeriesEngine(estimator: TRIMPPlanEstimator())
        let short = await context.sandbox.simulate(engine: engine, evaluator: PlanEvaluator(), today: today, guardrails: guardrails)
        #expect(!short.evaluation.findings.contains { $0.rule == .longestRun })
        guardrails.longestRunLookBackDays = 60
        let long = await context.sandbox.simulate(engine: engine, evaluator: PlanEvaluator(), today: today, guardrails: guardrails)
        #expect(long.evaluation.findings.contains { $0.rule == .longestRun })
    }

    @Test("the plan's paradigm rules run on the sessions still to come")
    func paradigmRules() async throws {
        let context = try await makeContext(paradigm: .polarized8020, hardOn: [1, 2, 3, 4, 5], microsFrom: [1])
        let output = try await evaluate(context)
        let rules = Set(output.findings.map(\.rule))
        #expect(rules.isSuperset(of: ["hard_session_spacing", "hard_sessions_per_micro", "intensity_distribution"]))
        #expect(!output.notes.contains { $0.contains("stores no training paradigm") })
        let drafted = await DraftSupport.assessment(context)
        #expect(Set(drafted.findings.map(\.rule)).contains("hard_sessions_per_micro"))
    }

    @Test("a micro-cycle under way is reported today for its hard sessions, and not for its intensity shares")
    func microUnderWay() async throws {
        let context = try await makeContext(paradigm: .polarized8020, hardOn: [0, 1, 2, 3], microsFrom: [-2])
        let output = try await evaluate(context)
        #expect(output.findings.filter { $0.rule == "hard_sessions_per_micro" }.map(\.day) == ["2025-12-20"])
        #expect(!output.findings.contains { $0.rule == "intensity_distribution" })
    }

    @Test("a new plan's draft that is laid out anew has no paradigm rules, a copy keeps them")
    func drafts() async throws {
        let context = try await makeContext(paradigm: .polarized8020, hardOn: [1, 2, 3, 4, 5], microsFrom: [1])
        try await context.sandbox.startNewPlan(named: "Copy", copyingCurrent: true, today: today)
        var found = await DraftSupport.assessment(context).findings.map(\.rule)
        #expect(found.contains("hard_session_spacing"))
        try await context.sandbox.layOut(await context.sandbox.cycles, targetRaceID: UUID(), today: today)
        found = await DraftSupport.assessment(context).findings.map(\.rule)
        #expect(!found.contains("hard_session_spacing"))
    }

    @Test("low form is only a warning on a short recovery run, unless another sport is planned that day")
    func recoveryRunDays() {
        let athlete = AthleteProfile.fixture()
        let recovery = run("Recovery run", minutes: 30, zone: 1, type: .recovery)
        var ride = run("Ride", minutes: 60, zone: 2, type: .easy)
        ride.sport = .cycling
        let check = PlanRuleCheck(
            plans: [
                PlannedActivity(workoutID: recovery.id, date: day(1, hour: 8)),
                PlannedActivity(workoutID: recovery.id, date: day(2, hour: 8)),
                PlannedActivity(workoutID: ride.id, date: day(2, hour: 18)),
            ],
            workouts: [recovery, ride], cycles: [], athlete: athlete, today: today)
        let metrics = (1...2).map {
            FitnessMetrics(day: day($0), load: 50, ctl: 50, atl: 90, tsb: -40, monotony: 1, strain: 100, isProjected: true, isWarmingUp: false)
        }

        let findings = check.evaluate(with: PlanEvaluator(), metrics: metrics, races: [], done: []).findings

        #expect(findings.filter { $0.rule == .tsbBand }.map(\.severity) == [.warning, .risk])
    }

    @Test("a run done today on a recovery day is judged as recovery, and as too long past 45 minutes")
    func doneRecoveryRunDay() {
        let recovery = run("Recovery run", minutes: 30, zone: 1, type: .recovery)
        let check = PlanRuleCheck(
            plans: [PlannedActivity(workoutID: recovery.id, date: day(0, hour: 8), completedActivityID: UUID())],
            workouts: [recovery], cycles: [], athlete: .fixture(), today: today)
        let metrics = [FitnessMetrics(day: day(0), load: 50, ctl: 50, atl: 90, tsb: -40, monotony: 1, strain: 100, isProjected: false, isWarmingUp: false)]
        func severities(minutes: Double) -> [Severity] {
            check.evaluate(with: PlanEvaluator(), metrics: metrics, races: [], done: [(start: day(0, hour: 8), duration: minutes * 60)])
                .findings.filter { $0.rule == .tsbBand }.map(\.severity)
        }

        #expect(severities(minutes: 30) == [.warning])
        #expect(severities(minutes: 60) == [.risk])
    }
}
