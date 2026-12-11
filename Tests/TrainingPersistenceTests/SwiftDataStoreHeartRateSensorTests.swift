import Foundation
import SwiftData
import Testing
import TrainingCore
@testable import TrainingPersistence

@Suite("SwiftData heart rate sensor")
struct SwiftDataStoreHeartRateSensorTests {
    @Test("workouts with heart rate and no sensor are listed until it is set")
    func listAndSet() async throws {
        let container = try TestContainers.make(cloudKitDatabase: .none, isStoredInMemoryOnly: true)
        let store = SwiftDataStore(modelContainer: container)
        let workoutID = UUID()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let activity = Activity(
            source: .healthKit(workoutID), sport: .running, start: start, duration: 600,
            heartRate: [HeartRateSample(time: start, bpm: 140)]
        )
        let silent = Activity(
            source: .healthKit(UUID()), sport: .running, start: start.addingTimeInterval(3_600), duration: 600
        )
        try await store.upsert([activity, silent])
        #expect(try await store.workoutsWithoutHeartRateSensors() == [workoutID: activity.id])

        let sensor = HeartRateSensor(name: "HR31", manufacturer: "COROS", firmwareVersion: "1.0", readingCount: 1)
        #expect(try await store.setHeartRateSensors([activity.id: [sensor], UUID(): []]) == 1)
        #expect(try await store.activity(id: activity.id)?.heartRateSensors == [sensor])
        #expect(try await store.workoutsWithoutHeartRateSensors().isEmpty)
    }

    @Test("the backfill works through more than a batch, skipping a record it can't read")
    func batches() async throws {
        let container = try TestContainers.make(cloudKitDatabase: .none, isStoredInMemoryOnly: true)
        let context = ModelContext(container)
        context.insert(ActivityRecord(id: UUID(), sourceKey: "broken", start: .distantPast, payload: Data("{".utf8)))
        try context.save()
        let store = SwiftDataStore(modelContainer: container)
        try await store.upsert((0..<60).map { index in
            let start = Date(timeIntervalSince1970: 1_700_000_000 + Double(index) * 3_600)
            return Activity(
                source: .healthKit(UUID()), sport: .running, start: start, duration: 600,
                heartRate: [HeartRateSample(time: start, bpm: 140)]
            )
        })

        let missing = try await store.workoutsWithoutHeartRateSensors()
        #expect(missing.count == 60)
        let sensors = Dictionary(uniqueKeysWithValues: missing.values.map { ($0, [HeartRateSensor]()) })
        #expect(try await store.setHeartRateSensors(sensors) == 60)
        #expect(try await store.workoutsWithoutHeartRateSensors().isEmpty)
    }
}
