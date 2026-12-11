import Foundation
import Testing
@testable import TrainingCore

@Suite("Shoes (IOS-145)")
struct ShoeTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private struct StubImporter: ActivityImporting {
        let activities: [Activity]
        func importActivities(since anchor: ImportAnchor?) async throws -> ImportResult {
            ImportResult(upserted: activities, deletedSources: [], anchor: nil)
        }
    }

    @MainActor
    private func makeModel() -> (InMemoryStore, TrainingModel) {
        let store = InMemoryStore()
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store,
            athleteStore: store, shoeStore: store)
        return (store, TrainingModel(stores: stores, athlete: .fixture()))
    }

    private func run(_ venue: Venue? = nil, sport: Sport = .running, at start: Date, meters: Double = 5000) -> Activity {
        Activity(source: .healthKit(UUID()), sport: sport, venue: venue, start: start, duration: 1800, distanceMeters: meters)
    }

    @Test("a venue gives a kind, and a sport without shoes none")
    func kinds() {
        #expect(ShoeKind(sport: .running, venue: nil) == .road)
        #expect(ShoeKind(sport: .running, venue: .outdoor(.offtrail)) == .trail)
        #expect(ShoeKind(sport: .running, venue: .indoor(.treadmill)) == .indoor)
        #expect(ShoeKind(sport: .running, venue: .indoor(.track)) == .track)
        #expect(ShoeKind(sport: .walking, venue: .outdoor(.road)) == .road)
        #expect(ShoeKind(sport: .cycling, venue: .outdoor(.road)) == nil)
    }

    @MainActor
    @Test("a kind has one default pair, and retiring gives up the defaults")
    func oneDefault() async throws {
        let (_, model) = makeModel()
        let first = Shoe(name: " Alpha ", startingDistanceMeters: -4, defaultKinds: [.road, .trail])
        try await model.save(first)
        var second = Shoe(name: "Beta", defaultKinds: [.road])
        try await model.save(second)
        #expect(model.shoes.map(\.name) == ["Alpha", "Beta"])
        #expect(model.shoes[0].startingDistanceMeters == 0)
        #expect(model.shoes.map(\.defaultKinds) == [[.trail], [.road]])

        second.retiredDate = start
        try await model.save(second)
        #expect(model.shoes[1].defaultKinds.isEmpty)
    }

    @MainActor
    @Test("new activities get the default pair for their venue; old and already imported ones don't")
    func assignment() async throws {
        let (store, model) = makeModel()
        let road = Shoe(name: "Road", addedDate: start, defaultKinds: [.road])
        let trail = Shoe(name: "Trail", addedDate: start, defaultKinds: [.trail])
        try await model.save(road)
        try await model.save(trail)

        let onRoad = run(at: start)
        let onTrail = run(.outdoor(.trail), at: start.addingTimeInterval(3600))
        let ride = run(sport: .cycling, at: start.addingTimeInterval(7200))
        let old = run(at: start.addingTimeInterval(-30 * 86_400))
        let importer = StubImporter(activities: [onRoad, onTrail, ride, old])
        try await model.importActivities(from: importer, asOf: start)
        let stored = try await store.activities(ids: [onRoad.id, onTrail.id, ride.id, old.id])
        #expect(stored[onRoad.id]?.shoeID == road.id)
        #expect(stored[onTrail.id]?.shoeID == trail.id)
        #expect(stored[ride.id]?.shoeID == nil)
        #expect(stored[old.id]?.shoeID == nil)

        // Changed by the athlete, then imported again.
        try await model.editActivity(
            id: onRoad.id, sport: .running, venue: nil, title: nil, perceivedExertion: nil, notes: nil,
            tags: nil, shoeID: trail.id, asOf: start)
        try await model.importActivities(from: importer, asOf: start)
        #expect(try await store.activity(id: onRoad.id)?.shoeID == trail.id)
    }

    @MainActor
    @Test("a sport done without shoes keeps none")
    func shoelessSport() async throws {
        let (store, model) = makeModel()
        let pair = Shoe(name: "Road", addedDate: start, defaultKinds: [.road])
        try await model.save(pair)
        let first = run(at: start)
        let second = run(at: start.addingTimeInterval(3600))
        try await model.importActivities(from: StubImporter(activities: [first, second]), asOf: start)

        try await model.setSport(.cycling, venue: nil, forActivityID: first.id, asOf: start)
        try await model.editActivity(
            id: second.id, sport: .cycling, venue: nil, title: nil, perceivedExertion: nil, notes: nil,
            tags: nil, shoeID: pair.id, asOf: start)

        let stored = try await store.activities(ids: [first.id, second.id])
        #expect(stored[first.id]?.shoeID == nil)
        #expect(stored[second.id]?.shoeID == nil)
    }

    @MainActor
    @Test("a pair's distance is what it started with plus its activities; a worn pair is retired, not deleted")
    func distanceAndRemoval() async throws {
        let (_, model) = makeModel()
        let worn = Shoe(name: "Worn", startingDistanceMeters: 100_000, addedDate: start, defaultKinds: [.road])
        let unused = Shoe(name: "Unused", addedDate: start)
        try await model.save(worn)
        try await model.save(unused)
        try await model.importActivities(
            from: StubImporter(activities: [run(at: start, meters: 5000), run(at: start.addingTimeInterval(7200), meters: 7000)]),
            asOf: start)
        #expect(try await model.shoeDistances() == [worn.id: 112_000, unused.id: 0])

        #expect(try await model.removeShoe(id: unused.id, asOf: start) == .deleted)
        #expect(try await model.removeShoe(id: worn.id, asOf: start) == .retired)
        #expect(model.shoes.map(\.id) == [worn.id])
        #expect(model.shoes[0].isRetired)
        #expect(model.shoes[0].defaultKinds.isEmpty)
    }
}
