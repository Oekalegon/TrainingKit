import Foundation
import Testing
@testable import TrainingCore

/// `TrainingModel`'s route API and the routes an import leaves behind (MAC-108).
@MainActor
@Suite("TrainingModel routes", .serialized)
struct TrainingModelRouteTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)
    private let today = Date(timeIntervalSince1970: 1_700_100_000)

    private func makeModel(routes: Bool = true) -> (InMemoryStore, TrainingModel) {
        let store = InMemoryStore()
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store,
            cycleStore: store, raceStore: store, athleteStore: store,
            routeStore: routes ? store : nil
        )
        return (store, TrainingModel(stores: stores, athlete: .fixture(restingHeartRateBPM: 50, maxHeartRateBPM: 190)))
    }

    private func points(_ latitudes: [Double]) -> [RoutePoint] {
        latitudes.enumerated().map { index, latitude in
            RoutePoint(latitude: latitude, longitude: 5, altitude: nil, timestamp: start.addingTimeInterval(Double(index)))
        }
    }

    /// Stores each activity's route before reporting it, as `HealthKitActivityImporter` does.
    private struct RouteStoringImporter: ActivityImporting {
        let activities: [Activity]
        let routeStore: any RouteStore
        let points: [RoutePoint]
        func importActivities(since anchor: ImportAnchor?) async throws -> ImportResult {
            for activity in activities {
                try await routeStore.saveRoute(ActivityRoute(activityID: activity.id, points: points))
            }
            return ImportResult(upserted: activities, deletedSources: [], anchor: ImportAnchor(data: Data([1])))
        }
    }

    private struct TableReader: ActivityRouteReading {
        let routes: [ActivitySource: [RoutePoint]]
        func canReadRoute(for source: ActivitySource) -> Bool { source.hasNaturalKey }
        func readRoute(activityID: UUID, source: ActivitySource) async throws -> ActivityRoute? {
            routes[source].map { ActivityRoute(activityID: activityID, points: $0) }
        }
    }

    @Test("a workout the athlete deleted, reported again, leaves no route behind")
    func tombstonedImportLeavesNoRoute() async throws {
        let (store, model) = makeModel()
        let source = ActivitySource.healthKit(UUID())
        let deleted = Activity(source: source, sport: .running, start: start, duration: 1800)
        try await store.upsert([deleted])
        try await store.deleteActivity(id: deleted.id)
        let reported = Activity(source: source, sport: .running, start: start, duration: 1800)
        let kept = Activity(source: .healthKit(UUID()), sport: .running, start: start.addingTimeInterval(7200), duration: 1800)

        try await model.importActivities(
            from: RouteStoringImporter(activities: [reported, kept], routeStore: store, points: points([52])), asOf: today
        )

        #expect(try await store.activity(source: source) == nil)
        #expect(try await store.activityIDsWithRoute() == [kept.id])
        #expect(try await model.route(activityID: kept.id)?.points == points([52]))
    }

    @Test("a catch-up pass stores routes and the loaded activities show the new bounds")
    func catchUpReloads() async throws {
        let (store, model) = makeModel()
        let activity = Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 1800)
        try await store.upsert([activity])
        try await model.load(in: start.addingTimeInterval(-86_400)...start.addingTimeInterval(86_400), asOf: today)
        #expect(model.activities.first?.geographicBounds == nil)

        let result = try await model.catchUpRoutes(using: TableReader(routes: [activity.source: points([52, 53])]))

        #expect(result == RouteCatchUpResult(routesSaved: 1))
        #expect(model.activities.first?.geographicBounds == GeographicBounds(minLatitude: 52, maxLatitude: 53, minLongitude: 5, maxLongitude: 5))
        #expect(try await model.route(activityID: activity.id)?.points == points([52, 53]))
    }

    @Test("forgetting route checks lets a catch-up pass ask again")
    func forgetRouteChecks() async throws {
        let (store, model) = makeModel()
        let activity = Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 1800)
        try await store.upsert([activity])
        #expect(try await model.catchUpRoutes(using: TableReader(routes: [:])) == RouteCatchUpResult(checkedWithoutRoute: 1))

        try await model.forgetRouteChecks()

        #expect(try await store.activityIDsCheckedWithoutRoute().isEmpty)
        #expect(try await model.catchUpRoutes(using: TableReader(routes: [activity.source: points([52])])) == RouteCatchUpResult(routesSaved: 1))
    }

    @Test("without a route store there are no routes and nothing to catch up")
    func withoutRouteStore() async throws {
        let (store, model) = makeModel(routes: false)
        let activity = Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 1800)
        try await store.upsert([activity])

        #expect(try await model.catchUpRoutes(using: TableReader(routes: [activity.source: points([52])])) == nil)
        #expect(try await model.route(activityID: activity.id) == nil)
        #expect(try await store.activityIDsWithRoute().isEmpty)
    }
}
