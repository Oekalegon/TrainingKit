import Foundation
import Testing
@testable import TrainingCore

@Suite("InMemoryStore routes")
struct InMemoryRouteStoreTests {
    private func route(for activityID: UUID, latitude: Double = 52) -> ActivityRoute {
        ActivityRoute(activityID: activityID, points: [
            RoutePoint(latitude: latitude, longitude: 5, altitude: 3, timestamp: Date(timeIntervalSince1970: 0)),
        ])
    }

    private func activity(_ source: ActivitySource = .healthKit(UUID()), start: Double = 1_700_000_000) -> Activity {
        Activity(source: source, sport: .running, start: Date(timeIntervalSince1970: start), duration: 1800)
    }

    @Test("a saved route is fetched by activity id, and saving again replaces it")
    func saveFetchReplace() async throws {
        let store = InMemoryStore()
        let id = UUID()

        try await store.saveRoute(route(for: id))
        try await store.saveRoute(route(for: id, latitude: 53))

        #expect(try await store.route(activityID: id) == route(for: id, latitude: 53))
        #expect(try await store.route(activityID: UUID()) == nil)
        #expect(try await store.activityIDsWithRoute() == [id])
    }

    @Test("deleting a route removes only that one")
    func deleteRoute() async throws {
        let store = InMemoryStore()
        let kept = UUID(), deleted = UUID()
        try await store.saveRoute(route(for: kept))
        try await store.saveRoute(route(for: deleted))

        try await store.deleteRoute(activityID: deleted)
        try await store.deleteRoute(activityID: UUID())

        #expect(try await store.activityIDsWithRoute() == [kept])
    }

    @Test("an activity with a route isn't marked routeless, and saving a route clears the mark")
    func routelessMarks() async throws {
        let store = InMemoryStore()
        let withRoute = UUID(), without = UUID(), later = UUID()
        try await store.saveRoute(route(for: withRoute))

        try await store.markCheckedWithoutRoute([withRoute, without, later])
        try await store.markCheckedWithoutRoute([without])
        #expect(try await store.activityIDsCheckedWithoutRoute() == [without, later])

        try await store.saveRoute(route(for: later))
        #expect(try await store.activityIDsCheckedWithoutRoute() == [without])
    }

    @Test("deleting an activity deletes its route and its mark")
    func deletingActivityDeletesRoute() async throws {
        let store = InMemoryStore()
        let byID = activity(), bySource = activity(), routeless = activity(), kept = activity()
        try await store.upsert([byID, bySource, routeless, kept])
        for activity in [byID, bySource, kept] { try await store.saveRoute(route(for: activity.id)) }
        try await store.markCheckedWithoutRoute([routeless.id])

        try await store.deleteActivity(id: byID.id)
        try await store.deleteActivity(source: bySource.source)
        try await store.deleteActivity(id: routeless.id)

        #expect(try await store.activityIDsWithRoute() == [kept.id])
        #expect(try await store.activityIDsCheckedWithoutRoute().isEmpty)
    }

    @Test("activitySources lists every activity, join pieces included")
    func activitySourcesIncludesJoinPieces() async throws {
        let store = InMemoryStore()
        let first = activity(start: 1_700_000_000), second = activity(start: 1_700_001_000), manual = activity(.manual)
        try await store.upsert([first, second, manual])
        let joined = Activity.joined(first, second)
        try await store.saveJoin(joined, components: [first.id, second.id], replacing: [])

        let sources = try await store.activitySources()

        #expect(sources == [
            first.id: first.source, second.id: second.source, manual.id: .manual, joined.id: joined.source,
        ])
    }
}
