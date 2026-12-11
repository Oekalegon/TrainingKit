import Foundation
import Testing
@testable import TrainingCore

@Suite("Heart rate sensor")
struct HeartRateSensorTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)
    private let strap = HeartRateSensor(name: "HR31", manufacturer: "COROS", sourceName: "Bluetooth Device")
    private let watch = HeartRateSensor(model: "Watch", sourceName: "Apple Watch")

    private func run(
        at offset: TimeInterval = 0, source: ActivitySource? = nil, readings: Int = 1, sensor: HeartRateSensor? = nil
    ) -> Activity {
        let begin = start.addingTimeInterval(offset)
        return Activity(
            source: source ?? .healthKit(UUID()), sport: .running, start: begin, duration: 600,
            heartRate: (0..<readings).map { HeartRateSample(time: begin.addingTimeInterval(Double($0)), bpm: 140) },
            heartRateSensors: sensor.map { sensor in
                var counted = sensor
                counted.readingCount = readings
                return sensor.isEmpty ? [] : [counted]
            }
        )
    }

    private struct Reader: WorkoutHeartRateSensorReading {
        let found: [UUID: HeartRateSensor]
        func heartRateSensors(ofWorkouts ids: [UUID]) async throws -> [UUID: [HeartRateSensor]] {
            found.filter { ids.contains($0.key) }.mapValues { [$0] }
        }
    }

    private struct Importer: ActivityImporting {
        let activity: Activity
        func importActivities(since anchor: ImportAnchor?) async throws -> ImportResult {
            ImportResult(upserted: [activity], deletedSources: [], anchor: nil)
        }
    }

    @MainActor
    private func model(_ store: InMemoryStore) -> TrainingModel {
        TrainingModel(
            stores: StoreSet(
                activityStore: store, planStore: store, workoutStore: store, cycleStore: store,
                raceStore: store, athleteStore: store
            ),
            athlete: .fixture()
        )
    }

    private func counted(_ sensor: HeartRateSensor, _ count: Int) -> HeartRateSensor {
        var sensor = sensor
        sensor.readingCount = count
        return sensor
    }

    @Test("every sensor is listed, the one with the most readings first, and a tie keeps the order")
    func ranking() {
        #expect(HeartRateSensor.ranked([]).isEmpty)
        #expect(
            HeartRateSensor.ranked([counted(watch, 3), counted(strap, 2), counted(strap, 2)])
                == [counted(strap, 4), counted(watch, 3)])
        #expect(HeartRateSensor.ranked([counted(watch, 2), counted(strap, 2)]) == [counted(watch, 2), counted(strap, 2)])
        let app = HeartRateSensor(sourceName: "Some App")
        #expect(
            HeartRateSensor.ranked([counted(strap, 1), counted(app, 100), counted(HeartRateSensor(), 500)])
                == [counted(app, 100), counted(strap, 1)])
    }

    @Test("one device written by two sources or firmware versions is counted once, keeping the fullest value")
    func sameDevice() {
        var updated = strap
        updated.firmwareVersion = "2"
        updated.sourceName = "Some App"
        #expect(
            HeartRateSensor.ranked([counted(strap, 3), counted(watch, 4), counted(updated, 3)])
                == [counted(updated, 6), counted(watch, 4)])
    }

    @Test("an activity stored without a sensor decodes as never read")
    func decoding() throws {
        let data = try JSONEncoder().encode(run())
        #expect(try JSONDecoder().decode(Activity.self, from: data).heartRateSensors == nil)
        let sensed = try JSONEncoder().encode(run(sensor: strap))
        #expect(try JSONDecoder().decode(Activity.self, from: sensed).heartRateSensors == [counted(strap, 1)])
    }

    @Test("a join ranks the sensors of all its pieces by their readings together")
    func join() {
        #expect(
            Activity.joined(run(readings: 2, sensor: watch), run(at: 700, readings: 5, sensor: strap)).heartRateSensors
                == [counted(strap, 5), counted(watch, 2)])
        #expect(Activity.joined(run(sensor: HeartRateSensor()), run(at: 700)).heartRateSensors == [])
        #expect(Activity.joined(run(), run(at: 700)).heartRateSensors == nil)
        let pieces = [
            run(readings: 40, sensor: strap), run(at: 700, readings: 35, sensor: watch),
            run(at: 1_400, readings: 60, sensor: watch),
        ]
        #expect(Activity.joined(pieces)?.heartRateSensors == [counted(watch, 95), counted(strap, 40)])
    }

    @Test("a re-import that reads no heart rate keeps the sensor, and one that does replaces it")
    @MainActor
    func reimport() async throws {
        let store = InMemoryStore()
        let stored = run(sensor: strap)
        try await store.upsert([stored])
        var again = stored
        again.heartRate = []
        again.heartRateSensors = nil
        try await model(store).importActivities(from: Importer(activity: again))
        #expect(try await store.activity(id: stored.id)?.heartRateSensors == [counted(strap, 1)])

        again.heartRate = stored.heartRate
        again.heartRateSensors = [watch]
        try await model(store).importActivities(from: Importer(activity: again))
        #expect(try await store.activity(id: stored.id)?.heartRateSensors == [watch])
    }

    @Test("the backfill asks about HealthKit workouts with heart rate, and again about an unanswered one")
    @MainActor
    func backfill() async throws {
        let found = UUID(), missing = UUID()
        let first = run(source: .healthKit(found))
        let second = run(at: 3_600, source: .healthKit(missing))
        let store = InMemoryStore()
        try await store.upsert([first, second, run(at: 7_200, source: .manual), run(at: 10_800, readings: 0)])
        let reader = Reader(found: [found: strap])

        #expect(try await model(store).backfillHeartRateSensors(using: reader) == 1)
        #expect(try await store.activity(id: first.id)?.heartRateSensors == [strap])
        #expect(try await store.workoutsWithoutHeartRateSensors() == [missing: second.id])
    }

    @Test("the backfill updates the join its pieces belong to")
    @MainActor
    func backfillJoin() async throws {
        let firstID = UUID(), secondID = UUID()
        let first = run(source: .healthKit(firstID), readings: 2)
        let second = run(at: 700, source: .healthKit(secondID), readings: 5)
        let merged = Activity.joined(first, second)
        let store = InMemoryStore()
        try await store.upsert([first, second])
        try await store.saveJoin(merged, components: [first.id, second.id], replacing: [])
        let reader = Reader(found: [firstID: counted(watch, 2), secondID: counted(strap, 5)])

        #expect(try await model(store).backfillHeartRateSensors(using: reader) == 2)
        #expect(try await store.activity(id: merged.id)?.heartRateSensors == [counted(strap, 5), counted(watch, 2)])
    }

    @Test("the backfill goes through more than a batch")
    @MainActor
    func batches() async throws {
        let activities = (0..<120).map { run(at: Double($0) * 3_600) }
        let store = InMemoryStore()
        try await store.upsert(activities)
        let reader = Reader(found: Dictionary(uniqueKeysWithValues: activities.compactMap { activity in
            guard case .healthKit(let id) = activity.source else { return nil }
            return (id, strap)
        }))
        #expect(try await model(store).backfillHeartRateSensors(using: reader) == 120)
    }
}
