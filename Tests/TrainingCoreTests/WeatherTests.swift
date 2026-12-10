import Foundation
import Testing
@testable import TrainingCore

@Suite("Weather")
struct WeatherTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func run(at offset: TimeInterval = 0, source: ActivitySource? = nil, weather: Weather? = nil) -> Activity {
        Activity(
            source: source ?? .healthKit(UUID()), sport: .running, start: start.addingTimeInterval(offset),
            duration: 600, weather: weather
        )
    }

    private struct Reader: WorkoutWeatherReading {
        let found: [UUID: Weather]
        func weather(ofWorkouts ids: [UUID]) async throws -> [UUID: Weather] {
            found.filter { ids.contains($0.key) }
        }
    }

    @Test("an activity stored without weather decodes as never read, and an unknown condition as none")
    func decoding() throws {
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(run())) as? [String: Any])
        #expect(object["weather"] == nil)
        object["weather"] = ["temperatureCelsius": 12.5, "condition": "frogs"]
        let decoded = try JSONDecoder().decode(Activity.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.weather == Weather(temperatureCelsius: 12.5))
    }

    @Test("a join takes the earliest piece's weather that has any")
    func join() {
        let warm = Weather(temperatureCelsius: 20)
        #expect(Activity.joined(run(weather: Weather()), run(at: 700, weather: warm)).weather == warm)
        #expect(Activity.joined(run(weather: Weather()), run(at: 700)).weather == Weather())
        #expect(Activity.joined(run(), run(at: 700)).weather == nil)
    }

    @Test("the backfill reads HealthKit workouts once, and leaves an unfound one to be asked again")
    @MainActor
    func backfill() async throws {
        let found = UUID(), missing = UUID()
        let first = run(source: .healthKit(found))
        let second = run(at: 3_600, source: .healthKit(missing))
        let manual = run(at: 7_200, source: .manual)
        let store = InMemoryStore()
        try await store.upsert([first, second, manual])
        let model = TrainingModel(
            stores: StoreSet(
                activityStore: store, planStore: store, workoutStore: store, cycleStore: store,
                raceStore: store, athleteStore: store
            ),
            athlete: .fixture()
        )
        let reader = Reader(found: [found: Weather(humidity: 0.8)])

        #expect(try await model.backfillWeather(using: reader) == 1)
        #expect(try await store.activity(id: first.id)?.weather == Weather(humidity: 0.8))
        #expect(try await store.workoutsWithoutWeather() == [missing: second.id])
        #expect(try await model.backfillWeather(using: reader) == 0)
    }

    @Test("a join gets its pieces' weather through the backfill")
    @MainActor
    func backfilledJoin() async throws {
        let workoutID = UUID()
        let first = run(source: .healthKit(workoutID))
        let second = run(at: 700)
        let store = InMemoryStore()
        try await store.upsert([first, second])
        let joined = try #require(Activity.joined([first, second]))
        try await store.saveJoin(joined, components: [first.id, second.id], replacing: [])
        let model = TrainingModel(
            stores: StoreSet(
                activityStore: store, planStore: store, workoutStore: store, cycleStore: store,
                raceStore: store, athleteStore: store
            ),
            athlete: .fixture()
        )
        let weather = Weather(temperatureCelsius: 7)

        #expect(try await model.backfillWeather(using: Reader(found: [workoutID: weather]), asOf: start) == 1)
        #expect(try await store.activity(id: joined.id)?.weather == weather)
    }
}
