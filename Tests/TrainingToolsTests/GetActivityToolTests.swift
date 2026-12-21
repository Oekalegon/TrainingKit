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
        #expect(output.date == "2025-12-20" && output.title == "Steady" && output.loadMethod.isEmpty == false)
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
}
