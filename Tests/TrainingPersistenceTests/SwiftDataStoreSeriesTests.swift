import Foundation
import SwiftData
import Testing
import TrainingCore
@testable import TrainingPersistence

@Suite("SwiftData series")
struct SwiftDataStoreSeriesTests {
    @Test("activities are listed until both series are set, and the series round-trip")
    func listAndSet() async throws {
        let container = try TestContainers.make(cloudKitDatabase: .none, isStoredInMemoryOnly: true)
        let store = SwiftDataStore(modelContainer: container)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let activity = Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 600)
        try await store.upsert([activity])
        #expect(try await store.activitiesMissingSeries() == [MissingSeries(
            activityID: activity.id, source: activity.source, start: start, lacksElevation: true, lacksCadence: true,
            lacksRunningDynamics: true, lacksPower: true
        )])

        let elevation = [ElevationSample(time: start, meters: 3)]
        #expect(try await store.setSeries([activity.id: SeriesUpdate(elevationSamples: elevation)]) == 1)
        #expect(try await store.activitiesMissingSeries().map(\.lacksElevation) == [false])

        let cadence = [CadenceSample(time: start, perMinute: 172)]
        #expect(try await store.setSeries([activity.id: SeriesUpdate(cadenceSamples: cadence), UUID(): SeriesUpdate()]) == 1)
        #expect(try await store.activitiesMissingSeries().map(\.lacksRunningDynamics) == [true])

        let dynamics = RunningDynamicsSeries(strideLength: [RunningDynamicsSample(time: start, value: 1.1)])
        #expect(try await store.setSeries([activity.id: SeriesUpdate(runningDynamics: dynamics)]) == 1)
        #expect(try await store.activitiesMissingSeries().map(\.lacksPower) == [true])

        let power = [PowerSample(time: start, watts: 240)]
        #expect(try await store.setSeries([activity.id: SeriesUpdate(powerSamples: power)]) == 1)
        // Readings without the kind of device they came from are still listed (IOS-184).
        #expect(try await store.activitiesMissingSeries().map(\.lacksPower) == [true])
        #expect(try await store.setSeries([activity.id: SeriesUpdate(powerSource: .stryd)]) == 1)
        #expect(try await store.activitiesMissingSeries().isEmpty)
        let result = try await store.activity(id: activity.id)
        #expect(result?.elevationSamples == elevation)
        #expect(result?.cadenceSamples == cadence)
        #expect(result?.runningDynamics == dynamics)
        #expect(result?.powerSamples == power)
        #expect(result?.powerSource == .stryd)
    }

    @Test("an activity stored before running dynamics existed is listed as lacking only them (IOS-129)")
    func legacyPayload() async throws {
        let container = try TestContainers.make(cloudKitDatabase: .none, isStoredInMemoryOnly: true)
        let store = SwiftDataStore(modelContainer: container)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var activity = Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 600)
        activity.apply(SeriesUpdate(elevationSamples: [], cadenceSamples: []))
        try await store.upsert([activity])
        #expect(try await store.activitiesMissingSeries() == [MissingSeries(
            activityID: activity.id, source: activity.source, start: start, lacksElevation: false, lacksCadence: false,
            lacksRunningDynamics: true, lacksPower: true
        )])
    }

    @Test("series are listed and set across more than a batch, skipping a record it can't read")
    func batches() async throws {
        let container = try TestContainers.make(cloudKitDatabase: .none, isStoredInMemoryOnly: true)
        let context = ModelContext(container)
        context.insert(ActivityRecord(id: UUID(), sourceKey: "broken", start: .distantPast, payload: Data("{".utf8)))
        try context.save()
        let store = SwiftDataStore(modelContainer: container)
        try await store.upsert((0..<60).map { index in
            Activity(
                source: .healthKit(UUID()), sport: .running,
                start: Date(timeIntervalSince1970: 1_700_000_000 + Double(index) * 3_600), duration: 600
            )
        })

        let missing = try await store.activitiesMissingSeries()
        #expect(missing.count == 60)
        let updates = Dictionary(uniqueKeysWithValues: missing.map {
            ($0.activityID, SeriesUpdate(
                elevationSamples: [], cadenceSamples: [], runningDynamics: RunningDynamicsSeries(), powerSamples: []
            ))
        })
        #expect(try await store.setSeries(updates) == 60)
        #expect(try await store.activitiesMissingSeries().isEmpty)
    }

    @Test("a stored activity with power but no power efforts is worked out by the best-effort backfill (IOS-185)")
    func powerEffortBackfill() async throws {
        let container = try TestContainers.make(cloudKitDatabase: .none, isStoredInMemoryOnly: true)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var activity = Activity(source: .healthKit(UUID()), sport: .cycling, start: start, duration: 1_800)
        activity.powerSamples = (0..<240).map { PowerSample(time: start.addingTimeInterval(Double($0) * 5), watts: 220) }
        // Written as an older version did: with the power, without its efforts.
        let context = ModelContext(container)
        context.insert(try ActivityRecord(activity: activity))
        try context.save()

        let store = SwiftDataStore(modelContainer: container)
        #expect(try await store.backfillBestEfforts() == 1)
        let result = try #require(try await store.activity(id: activity.id))
        #expect(result.powerEfforts?.bestMeanPowers.first?.watts == 220)
        #expect(try await store.backfillBestEfforts() == 0)
    }
}

@Suite("SwiftData power effort read (IOS-187)")
struct SwiftDataPowerEffortReadTests {
    @Test("only activities with power efforts are read, with their efforts and source but none of the samples")
    func lightRead() async throws {
        let container = try TestContainers.make(cloudKitDatabase: .none, isStoredInMemoryOnly: true)
        let store = SwiftDataStore(modelContainer: container)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var ride = Activity(source: .healthKit(UUID()), sport: .cycling, start: start, duration: 3_600)
        ride.powerSamples = (0..<720).map { PowerSample(time: start.addingTimeInterval(Double($0) * 5), watts: 200) }
        ride.heartRate = (0..<3_600).map { HeartRateSample(time: start.addingTimeInterval(Double($0)), bpm: 140) }
        ride.powerSource = .powerMeter
        let plain = Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 600)
        try await store.upsert([ride, plain])

        let read = try await store.powerEffortActivities(in: start.addingTimeInterval(-60)...start.addingTimeInterval(60))

        #expect(read.count == 1)
        let result = try #require(read.first)
        #expect(result.id == ride.id && result.sport == .cycling && result.powerSource == .powerMeter)
        let stored = try await store.activity(id: ride.id)
        #expect(result.powerEfforts != nil && result.powerEfforts == stored?.powerEfforts)
        #expect(result.heartRate.isEmpty && result.powerSamples == nil)
    }
}

@Suite("SwiftData best effort read (IOS-189)")
struct SwiftDataBestEffortReadTests {
    @Test("a run is read with its best efforts and none of its samples")
    func lightRead() async throws {
        let container = try TestContainers.make(cloudKitDatabase: .none, isStoredInMemoryOnly: true)
        let store = SwiftDataStore(modelContainer: container)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var run = Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 1_200)
        run.speed = (0..<240).map { SpeedSample(time: start.addingTimeInterval(Double($0) * 5), metersPerSecond: 4) }
        run.heartRate = (0..<1_200).map { HeartRateSample(time: start.addingTimeInterval(Double($0)), bpm: 150) }
        let ride = Activity(source: .healthKit(UUID()), sport: .cycling, start: start, duration: 600)
        try await store.upsert([run, ride])

        let read = try await store.bestEffortActivities(in: start.addingTimeInterval(-60)...start.addingTimeInterval(60))

        let stored = try await store.activity(id: run.id)
        let result = try #require(read.first { $0.id == run.id })
        #expect(result.sport == .running)
        #expect(result.bestEfforts?.isEmpty == false && result.bestEfforts == stored?.bestEfforts)
        #expect(result.heartRate.isEmpty && result.speed.isEmpty)
    }
}
