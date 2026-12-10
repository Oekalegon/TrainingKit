import Foundation
import SwiftData
import Testing
@testable import TrainingCore
@testable import TrainingPersistence

@Suite("SwiftDataStore best efforts (IOS-139)")
struct SwiftDataStoreBestEffortTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func run() -> Activity {
        Activity(
            source: .healthKit(UUID()), sport: .running, start: start, duration: 200,
            speed: (0...40).map { SpeedSample(time: start.addingTimeInterval(Double($0) * 5), metersPerSecond: 5) }
        )
    }

    @Test("a write works them out")
    func write() async throws {
        let store = SwiftDataStore(modelContainer: try TestContainers.make(cloudKitDatabase: .none, isStoredInMemoryOnly: true))
        let activity = run()
        try await store.upsert([activity])
        #expect(try await store.activity(id: activity.id)?.bestEfforts?.count == 3)
    }

    @Test("a record stored without them is backfilled once, with its tombstones left alone")
    func backfill() async throws {
        let container = try TestContainers.make(cloudKitDatabase: .none, isStoredInMemoryOnly: true)
        let context = ModelContext(container)
        let legacy = run()
        context.insert(try ActivityRecord(activity: legacy))
        try context.save()
        let store = SwiftDataStore(modelContainer: container)
        #expect(try await store.activity(id: legacy.id)?.bestEfforts == nil)

        let deleted = run()
        try await store.upsert([deleted])
        try await store.deleteActivity(id: deleted.id)

        #expect(try await store.backfillBestEfforts() == 1)
        #expect(try await store.activity(id: legacy.id) == legacy.withBestEfforts)
        #expect(try await store.tombstonedSources(among: [deleted.source]) == [deleted.source])
        #expect(try await store.backfillBestEfforts() == 0)
    }

    @Test("an unreadable record is skipped, and a ride is left as it was")
    func unreadableAndOtherSports() async throws {
        let container = try TestContainers.make(cloudKitDatabase: .none, isStoredInMemoryOnly: true)
        let context = ModelContext(container)
        var ride = run()
        ride.sport = .cycling
        let broken = ActivityRecord(id: UUID(), sourceKey: "broken", start: start, payload: Data("{".utf8))
        context.insert(try ActivityRecord(activity: ride))
        context.insert(broken)
        // More than one batch.
        for _ in 0..<60 { context.insert(try ActivityRecord(activity: run())) }
        try context.save()
        let store = SwiftDataStore(modelContainer: container)

        #expect(try await store.backfillBestEfforts() == 60)
        #expect(try await store.activity(id: ride.id)?.bestEfforts == nil)
        #expect(try await store.backfillBestEfforts() == 0)
    }

    @Test("the model backfills and reloads what it has loaded")
    @MainActor
    func model() async throws {
        let container = try TestContainers.make(cloudKitDatabase: .none, isStoredInMemoryOnly: true)
        let context = ModelContext(container)
        context.insert(try ActivityRecord(activity: run()))
        try context.save()
        let store = SwiftDataStore(modelContainer: container)
        let model = TrainingModel(
            stores: StoreSet(
                activityStore: store, planStore: store, workoutStore: store, cycleStore: store,
                raceStore: store, athleteStore: store
            ),
            athlete: .fixture()
        )
        try await model.load(in: start.addingTimeInterval(-86_400)...start.addingTimeInterval(86_400), asOf: start)
        #expect(model.activities.map(\.bestEfforts) == [nil])

        #expect(try await model.backfillBestEfforts() == 1)
        #expect(model.activities.first?.bestEfforts?.count == 3)
        #expect(try await model.backfillBestEfforts() == 0)
    }
}
