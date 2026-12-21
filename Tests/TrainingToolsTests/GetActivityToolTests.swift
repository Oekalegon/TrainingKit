import Foundation
import Testing
import TrainingCore
@testable import TrainingTools

@Suite("get_activity (KIT-15)")
struct GetActivityToolTests {
    private let start = Date(timeIntervalSince1970: 1_766_217_600)  // 2025-12-20T08:00:00Z

    /// A 3 km run at a steady 4 m/s (250 s/km), sampled every 10 s, with heart rate rising by 1 bpm per sample.
    private func run() -> Activity {
        let seconds = stride(from: 0, through: 750, by: 10).map { Double($0) }
        var activity = Activity(source: .manual, sport: .running, start: start, duration: 750, distanceMeters: 3_000)
        activity.speed = seconds.map { SpeedSample(time: start.addingTimeInterval($0), metersPerSecond: 4) }
        activity.heartRate = seconds.enumerated().map { HeartRateSample(time: start.addingTimeInterval($1), bpm: 120 + Double($0)) }
        activity.title = "Steady"
        activity.notes = "private note"
        activity.importedLoad = 40
        return activity
    }

    private func context(with activity: Activity) async throws -> ToolContext {
        let store = InMemoryStore()
        let athlete = AthleteProfile.fixture()
        try await store.save(athlete)
        try await store.upsert([activity])
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store, athleteStore: store)
        return ToolContext(stores: stores, sandbox: try await PlanSandbox(snapshotOf: stores), today: start, athlete: athlete)
    }

    @Test("the detail has splits from the speed samples and no streams, notes or route by default")
    func detail() async throws {
        let activity = run()
        let output = try await GetActivityTool().run(.init(id: activity.id.uuidString), context: try await context(with: activity))
        #expect(output.date == "2025-12-20" && output.title == "Steady" && output.loadMethod == "trimp_from_heart_rate" && output.load > 0)
        #expect(output.splits.count == 3)
        #expect(output.splits.allSatisfy { abs($0.paceSecondsPerKilometer - 250) < 0.001 && $0.distanceMeters == 1000 })
        #expect(output.heartRate.isEmpty && output.speed.isEmpty)
        let json = String(decoding: try JSONEncoder().encode(output), as: UTF8.self)
        #expect(!json.contains("private note") && !json.contains("geographicBounds"))
    }

    @Test("a short last split is kept, a tiny remainder is dropped")
    func lastSplit() {
        var activity = run()
        activity.speed = stride(from: 0, through: 400, by: 10).map { SpeedSample(time: start.addingTimeInterval(Double($0)), metersPerSecond: 4) }
        let splits = GetActivityTool.splits(of: activity)
        #expect(splits.count == 2 && abs(splits[1].distanceMeters - 600) < 0.001)
        activity.speed = Array(activity.speed.prefix(2))  // 40 m
        #expect(GetActivityTool.splits(of: activity).isEmpty)
    }

    @Test("streams are downsampled to maxPoints by averaging, and only when asked for")
    func streams() async throws {
        let activity = run()
        let ctx = try await context(with: activity)
        let output = try await GetActivityTool().run(
            .init(id: activity.id.uuidString, streams: ["heart_rate"], maxPoints: 10), context: ctx)
        #expect(output.heartRate.count == 10 && output.speed.isEmpty)
        #expect(output.heartRate == output.heartRate.sorted { $0.seconds < $1.seconds })
        let mean = output.heartRate.map(\.value).reduce(0, +) / 10
        #expect(abs(mean - 157.5) < 3)  // the mean of 120...196
        #expect(abs(output.heartRate[0].value - 123.5) < 1)  // the first bucket averages the first 8 samples
        let all = try await GetActivityTool().run(.init(id: activity.id.uuidString, streams: ["speed"]), context: ctx)
        #expect(all.speed.count == 76 && all.speed.allSatisfy { $0.value == 4 })
    }

    @Test("an unknown id, a bad id and an unknown stream are errors a model can read")
    func errors() async throws {
        let activity = run()
        let ctx = try await context(with: activity)
        await #expect(throws: GetActivityTool.NotFound.self) {
            _ = try await GetActivityTool().run(.init(id: UUID().uuidString), context: ctx)
        }
        await #expect(throws: GetActivityTool.NotFound.self) {
            _ = try await GetActivityTool().run(.init(id: "nope"), context: ctx)
        }
        await #expect(throws: GetActivityTool.UnknownStream.self) {
            _ = try await GetActivityTool().run(.init(id: activity.id.uuidString, streams: ["gps"]), context: ctx)
        }
    }

    @Test("a pause is not run: a long gap between samples adds neither distance nor time to a split")
    func pause() {
        var activity = run()
        // 500 s at 4 m/s (2 km), a 10-minute dropout, then 500 s more.
        let before = stride(from: 0, through: 500, by: 10).map { SpeedSample(time: start.addingTimeInterval(Double($0)), metersPerSecond: 4) }
        let after = stride(from: 1_100, through: 1_600, by: 10).map {
            SpeedSample(time: start.addingTimeInterval(Double($0)), metersPerSecond: 4)
        }
        activity.speed = before + after
        let splits = GetActivityTool.splits(of: activity)
        #expect(splits.count == 4)
        #expect(splits.allSatisfy { abs($0.paceSecondsPerKilometer - 250) < 0.001 })
    }

    @Test("steps, best efforts, conditions and perceived exertion come through; a strength session has no splits")
    func detailFields() async throws {
        var activity = run()
        activity.steps = [
            ActivityStep(block: 0, repetition: 0, step: 1, start: start, end: start.addingTimeInterval(500), distanceMeters: 2_000,
                averageHeartRateBPM: 150, wasGoalMet: true)]
        activity.bestEfforts = [BestEffort(distanceMeters: 1_000, startOffset: 0, duration: 250)]
        activity.perceivedExertion = 6
        activity.elevation = ElevationStats(gainMeters: 40, lossMeters: 35, minMeters: 5, maxMeters: 30)
        activity.weather = Weather(temperatureCelsius: 8)
        let output = try await GetActivityTool().run(.init(id: activity.id.uuidString), context: try await context(with: activity))
        #expect(output.steps == [.init(block: 0, repetition: 0, step: 1, durationSeconds: 500, distanceMeters: 2_000,
            paceSecondsPerKilometer: 250, averageHeartRateBPM: 150, wasGoalMet: true)])
        #expect(output.bestEfforts.contains(.init(distanceMeters: 1_000, durationSeconds: 250)))
        #expect(output.perceivedExertion == 6 && output.elevationGainMeters == 40 && output.temperatureCelsius == 8)
        var strength = Activity(source: .manual, sport: .strength, start: start, duration: 1_800)
        strength.importedLoad = 20
        let plain = try await GetActivityTool().run(.init(id: strength.id.uuidString), context: try await context(with: strength))
        #expect(plain.splits.isEmpty && plain.steps.isEmpty && plain.heartRate.isEmpty && plain.distanceMeters == nil)
    }
}
