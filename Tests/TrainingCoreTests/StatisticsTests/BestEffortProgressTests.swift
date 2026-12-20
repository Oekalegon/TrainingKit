import Foundation
import Testing
@testable import TrainingCore

@Suite("Best effort progress (IOS-189)")
struct BestEffortProgressTests {
    private let today = Date(timeIntervalSince1970: 1_700_000_000)

    private func run(
        daysAgo: Double, tenK: TimeInterval? = nil, fiveK: TimeInterval? = nil, sport: Sport = .running
    ) -> Activity {
        var efforts: [BestEffort] = []
        if let fiveK { efforts.append(BestEffort(distanceMeters: 5_000, startOffset: 0, duration: fiveK)) }
        if let tenK { efforts.append(BestEffort(distanceMeters: 10_000, startOffset: 0, duration: tenK)) }
        var activity = Activity(
            source: .healthKit(UUID()), sport: sport, start: today.addingTimeInterval(-daysAgo * 86_400), duration: 4_000)
        activity.bestEfforts = efforts
        return activity
    }

    @Test("each week's point is the fastest stretch in the last six weeks, and an old best drops out of the window")
    func window() {
        let runs = [run(daysAgo: 60, tenK: 3_500), run(daysAgo: 30, tenK: 3_900), run(daysAgo: 3, tenK: 3_700)]
        let points = BestEffortProgress.series(activities: runs, distance: .kilometers10, through: today, weeks: 4)
        // Points 21, 14, 7 and 0 days back. The run 60 days ago is 39 days before the first point, so it counts there, and
        // 46 days before the second, so it has dropped out; the run 30 days ago stays until it is 42 days old.
        #expect(points.map(\.seconds) == [3_500, 3_900, 3_900, 3_700])
    }

    @Test("a week with no effort of the distance has no point; the pace is seconds per kilometre")
    func gapsAndPace() throws {
        let runs = [run(daysAgo: 3, tenK: 3_600), run(daysAgo: 100, fiveK: 1_600)]
        let points = BestEffortProgress.series(activities: runs, distance: .kilometers10, through: today, weeks: 26)
        // Only today's point holds it: the earlier weekly points lie before the run.
        #expect(points.count == 1)
        let last = try #require(points.last)
        #expect(last.secondsPerKilometer == 360)
        #expect(BestEffortProgress.series(activities: runs, distance: .kilometers5, through: today, weeks: 1).isEmpty)
    }

    @Test("another sport, no efforts and an effort at another distance give nothing")
    func filters() {
        let ride = run(daysAgo: 3, tenK: 1_000, sport: .cycling)
        let none = Activity(source: .healthKit(UUID()), sport: .running, start: today, duration: 100)
        #expect(BestEffortProgress.series(activities: [ride, none], distance: .kilometers10, through: today, weeks: 2).isEmpty)
        #expect(BestEffortProgress.series(activities: [run(daysAgo: 1, fiveK: 1_500)], distance: .kilometers10, through: today, weeks: 1).isEmpty)
        #expect(BestEffortProgress.series(activities: [], distance: .kilometers10, through: today, weeks: 0).isEmpty)
    }
}

@MainActor
@Suite("Best effort progress on the model (IOS-189)")
struct TrainingModelBestEffortProgressTests {
    @Test("the model reads the stored runs and returns the weekly points")
    func model() async throws {
        let today = Date(timeIntervalSince1970: 1_700_000_000)
        // 3 m/s for 4,000 s: the store works the best efforts out from the speed, so the 10 km takes 3,333 s.
        let start = today.addingTimeInterval(-86_400)
        var activity = Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 4_000)
        activity.speed = (0...800).map { SpeedSample(time: start.addingTimeInterval(Double($0) * 5), metersPerSecond: 3) }
        let store = InMemoryStore()
        try await store.upsert([activity])
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store,
            cycleStore: store, raceStore: store, athleteStore: store)
        let model = TrainingModel(stores: stores, athlete: AthleteProfile.fixture(timeZoneIdentifier: "UTC"))
        let points = try await model.bestEffortProgress(distance: .kilometers10, weeks: 3, asOf: today)
        #expect(points.count == 1 && abs((points.last?.seconds ?? 0) - 3_333) < 1)
    }
}
