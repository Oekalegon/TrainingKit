import Foundation
import SwiftData
import Testing
import TrainingCore
@testable import TrainingPersistence

@Suite("SwiftData weather")
struct SwiftDataStoreWeatherTests {
    @Test("workouts without weather are listed until it is set")
    func listAndSet() async throws {
        let container = try TestContainers.make(cloudKitDatabase: .none, isStoredInMemoryOnly: true)
        let store = SwiftDataStore(modelContainer: container)
        let workoutID = UUID()
        let activity = Activity(
            source: .healthKit(workoutID), sport: .running, start: Date(timeIntervalSince1970: 1_700_000_000), duration: 600
        )
        try await store.upsert([activity])
        #expect(try await store.workoutsWithoutWeather() == [workoutID: activity.id])

        let weather = Weather(temperatureCelsius: -3, humidity: 0.5, condition: .snow)
        #expect(try await store.setWeather([activity.id: weather, UUID(): Weather()]) == 1)
        #expect(try await store.activity(id: activity.id)?.weather == weather)
        #expect(try await store.workoutsWithoutWeather().isEmpty)
    }

    @Test("the backfill works through more than a batch, skipping a record it can't read")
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

        let missing = try await store.workoutsWithoutWeather()
        #expect(missing.count == 60)
        let weather = Dictionary(uniqueKeysWithValues: missing.values.map { ($0, Weather()) })
        #expect(try await store.setWeather(weather) == 60)
        #expect(try await store.workoutsWithoutWeather().isEmpty)
    }
}
