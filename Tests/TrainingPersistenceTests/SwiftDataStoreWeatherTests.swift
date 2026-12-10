import Foundation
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
}
