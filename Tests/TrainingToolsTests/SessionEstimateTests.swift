import Foundation
import Testing
import TrainingCore
@testable import TrainingTools

@Suite("Estimates per planned session (KIT-34)")
struct SessionEstimateTests {
    private let today = Date(timeIntervalSince1970: 1_766_232_000)  // 2025-12-20T12:00:00Z

    private func day(_ offset: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: today))!
    }

    /// Half an hour in zone 2 (140 bpm for the fixture) at `speed` m/s.
    private func run(daysAgo: Int, speed: Double) -> Activity {
        let start = day(-daysAgo).addingTimeInterval(8 * 3_600)
        let offsets = stride(from: 0.0, through: 1_800, by: 10)
        return Activity(
            source: .manual, sport: .running, start: start, duration: 1_800,
            heartRate: offsets.map { HeartRateSample(time: start.addingTimeInterval($0), bpm: 140) },
            speed: offsets.map { SpeedSample(time: start.addingTimeInterval($0), metersPerSecond: speed) })
    }

    private func makeContext(activities: [Activity]) async throws -> (ToolContext, StructuredWorkout) {
        let store = InMemoryStore()
        let athlete = AthleteProfile.fixture()
        try await store.save(athlete)
        try await store.upsert(activities)
        let easy = StructuredWorkout(
            name: "Easy", sport: .running,
            blocks: [WorkoutBlock(steps: [WorkoutStep(kind: .work, goal: .time(1_800), target: .heartRateZone(2))])])
        try await store.upsert([easy])
        try await store.upsert([PlannedActivity(workoutID: easy.id, date: day(1))])
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store,
            athleteStore: store, templateStore: store, trainingPlanStore: store)
        let context = ToolContext(
            stores: stores, sandbox: try await PlanSandbox(snapshotOf: stores, range: day(-60)...day(200)), today: today,
            athlete: athlete)
        return (context, easy)
    }

    private func listed(_ context: ToolContext) async throws -> SessionEstimate {
        let output = try await ListPlannedActivitiesTool().run(.init(from: "2025-12-20", to: "2025-12-27"), context: context)
        return try #require(output.planned.first?.estimate)
    }

    @Test("without earlier workouts the pace table is used and there is no range")
    func paceTable() async throws {
        let (context, _) = try await makeContext(activities: [])
        let estimate = try await listed(context)
        #expect(estimate.basis == "pace_table" && estimate.basedOnActivities == 0)
        #expect(estimate.durationSeconds == 1_800 && estimate.load > 0)
        #expect(estimate.distanceMeters != nil && estimate.distanceMinMeters == nil)
    }

    @Test("earlier workouts give the pace, a range from how much they differ, and agree with the totals")
    func fromHistory() async throws {
        let (context, easy) = try await makeContext(activities: [run(daysAgo: 3, speed: 2.5), run(daysAgo: 6, speed: 3.0)])
        let estimate = try await listed(context)
        #expect(estimate.basis == "past_workouts" && estimate.basedOnActivities == 2)
        let distance = try #require(estimate.distanceMeters)
        let low = try #require(estimate.distanceMinMeters)
        let high = try #require(estimate.distanceMaxMeters)
        #expect(low < distance && distance < high)
        #expect(estimate.durationSeconds == 1_800 && estimate.durationMinSeconds == nil)

        let week = try await GetPeriodStatsTool().run(.init(from: "2025-12-21", to: "2025-12-27"), context: context)
        #expect(abs(week.distanceMeters - distance) <= 1)
        #expect(abs(week.load - estimate.load) <= 0.05)

        let workout = try await GetWorkoutTool().run(.init(workoutIDs: [easy.id]), context: context)
        #expect(workout.workouts.first?.estimate?.distanceMeters == distance)
    }
}
