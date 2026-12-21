import Foundation
import Testing
import TrainingCore
@testable import TrainingTools

@Suite("Metrics tools (KIT-19)")
struct MetricsToolsTests {
    private let today = Date(timeIntervalSince1970: 1_766_232_000)  // 2025-12-20T12:00:00Z, a Saturday

    private func day(_ offset: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: today))!.addingTimeInterval(8 * 3_600)
    }

    /// A daily run of 50 TRIMP for the last `days` days before today, then today's rest.
    private func context(days: Int, load: (Int) -> Double = { _ in 50 }) async throws -> ToolContext {
        let store = InMemoryStore()
        let athlete = AthleteProfile.fixture()
        try await store.save(athlete)
        var activities: [Activity] = []
        for offset in -days ... -1 {
            var activity = Activity(source: .manual, sport: .running, start: day(offset), duration: 3_000, distanceMeters: 8_000)
            activity.importedLoad = load(offset)
            activities.append(activity)
        }
        try await store.upsert(activities)
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store, athleteStore: store)
        return ToolContext(stores: stores, sandbox: try await PlanSandbox(snapshotOf: stores), today: today, athlete: athlete)
    }

    @Test("load status agrees with the fitness series and sums the last 7 and 28 days")
    func status() async throws {
        let ctx = try await context(days: 60)
        let status = try await GetLoadStatusTool().run(.init(day: "2025-12-19"), context: ctx)
        let series = try await GetFitnessMetricsTool().run(.init(from: "2025-12-19", to: "2025-12-19"), context: ctx)
        #expect(status.ctl == series.rows[0].ctl && status.atl == series.rows[0].atl && status.tsb == series.rows[0].tsb)
        #expect(status.load7Day == 350 && status.load28Day == 1_400)
        #expect(status.acuteChronicRatio == status.atl / status.ctl)
        #expect(status.rampPerWeek7Day != nil && status.rampPerWeek28Day != nil && !status.isProjected)
    }

    @Test("ramp is the CTL rise per week; a steady load gives a ramp near zero and a rise gives a positive one")
    func ramp() async throws {
        let steady = try await GetLoadStatusTool().run(.init(day: "2025-12-19"), context: try await context(days: 200))
        #expect(abs(steady.rampPerWeek28Day ?? 99) < 1)
        let rising = try await GetLoadStatusTool().run(
            .init(day: "2025-12-19"), context: try await context(days: 60, load: { $0 > -14 ? 120 : 40 }))
        #expect((rising.rampPerWeek7Day ?? 0) > 3)
    }

    @Test("a day the series does not reach is an error, and the default day is today")
    func statusEdges() async throws {
        let ctx = try await context(days: 30)
        await #expect(throws: GetLoadStatusTool.NoData.self) {
            _ = try await GetLoadStatusTool().run(.init(day: "2020-01-01"), context: ctx)
        }
        let now = try await GetLoadStatusTool().run(.init(), context: ctx)
        #expect(now.day == "2025-12-20")
    }

    @Test("comparing two weeks gives differences, fractions and per-day figures, and flags unequal lengths")
    func compare() async throws {
        let ctx = try await context(days: 30, load: { $0 >= -7 ? 80 : 40 })
        let output = try await ComparePeriodsTool().run(
            .init(aFrom: "2025-12-13", aTo: "2025-12-19", bFrom: "2025-12-06", bTo: "2025-12-12"), context: ctx)
        let load = try #require(output.changes.first { $0.metric == "load" })
        #expect(load.a == 560 && load.b == 280 && load.difference == 280 && load.fraction == 1)
        #expect(output.notes.count == 1)
        let uneven = try await ComparePeriodsTool().run(
            .init(aFrom: "2025-12-13", aTo: "2025-12-19", bFrom: "2025-12-01", bTo: "2025-12-12"), context: ctx)
        #expect(uneven.a.days == 7 && uneven.b.days == 12 && uneven.notes.contains { $0.contains("differ in length") })
        let empty = try await ComparePeriodsTool().run(
            .init(aFrom: "2025-12-13", aTo: "2025-12-19", bFrom: "2024-01-01", bTo: "2024-01-07"), context: ctx)
        #expect(empty.changes.first { $0.metric == "load" }?.fraction == nil)
    }

    @Test("every metric explained has a unit and a tool, names are forgiving, and an unknown one lists the rest")
    func explain() async throws {
        let ctx = try await context(days: 1)
        for name in ExplainMetricTool.metrics.keys {
            let output = try await ExplainMetricTool().run(.init(metric: name), context: ctx)
            #expect(!output.definition.isEmpty && !output.unit.isEmpty && !output.tools.isEmpty)
        }
        let spaced = try await ExplainMetricTool().run(.init(metric: "Acute Chronic Ratio"), context: ctx)
        #expect(spaced.metric == "acute_chronic_ratio")
        await #expect(throws: ExplainMetricTool.UnknownMetric.self) {
            _ = try await ExplainMetricTool().run(.init(metric: "vo2"), context: ctx)
        }
    }

    @Test("every tool a definition points to is registered")
    func definitionsPointAtRealTools() {
        let names = Set(ToolRegistry.trainingReadTools().schemas().map(\.name))
        for entry in ExplainMetricTool.metrics.values { #expect(Set(entry.tools).isSubset(of: names)) }
    }
}
