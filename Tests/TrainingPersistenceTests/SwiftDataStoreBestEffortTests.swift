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
}
