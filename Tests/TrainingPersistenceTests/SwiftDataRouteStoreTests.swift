import Foundation
import SwiftData
import Testing
@testable import TrainingPersistence
import TrainingCore

@Suite("SwiftDataStore routes")
struct SwiftDataRouteStoreTests {
    private func makeStore() throws -> SwiftDataStore {
        SwiftDataStore(modelContainer: try TestContainers.make(cloudKitDatabase: .none, isStoredInMemoryOnly: true))
    }

    private func route(for activityID: UUID, latitude: Double = 52, count: Int = 3) -> ActivityRoute {
        // Spelled out step by step: as one `map` closure the expression took the CI runner's compiler
        // too long to type-check.
        var points: [RoutePoint] = []
        for index in 0..<count {
            let offset: Double = Double(index) / 1000
            let altitude: Double? = index == 1 ? nil : 2.5
            let accuracy: Double? = index == 2 ? nil : 4
            let time = Date(timeIntervalSinceReferenceDate: 800_000_000 + Double(index))
            points.append(RoutePoint(
                latitude: latitude + offset, longitude: 5.1, altitude: altitude, timestamp: time, horizontalAccuracy: accuracy
            ))
        }
        return ActivityRoute(activityID: activityID, points: points)
    }

    private func activity(_ source: ActivitySource = .healthKit(UUID()), start: Double = 1_700_000_000) -> Activity {
        Activity(source: source, sport: .running, start: Date(timeIntervalSince1970: start), duration: 1800)
    }

    @Test("a saved route reads back exactly, and saving again replaces it in one row")
    func saveFetchReplace() async throws {
        let container = try TestContainers.make(cloudKitDatabase: .none, isStoredInMemoryOnly: true)
        let store = SwiftDataStore(modelContainer: container)
        let id = UUID()

        try await store.saveRoute(route(for: id))
        #expect(try await store.route(activityID: id) == route(for: id))

        try await store.saveRoute(route(for: id, latitude: 40, count: 5))
        #expect(try await store.route(activityID: id) == route(for: id, latitude: 40, count: 5))
        #expect(try await store.route(activityID: UUID()) == nil)
        #expect(try await store.activityIDsWithRoute() == [id])
        let rows = try ModelContext(container).fetch(FetchDescriptor<ActivityRouteRecord>())
        #expect(rows.count == 1)
        #expect(rows.first?.pointCount == 5)
    }

    @Test("deleting a route removes only that one")
    func deleteRoute() async throws {
        let store = try makeStore()
        let kept = UUID(), deleted = UUID()
        try await store.saveRoute(route(for: kept))
        try await store.saveRoute(route(for: deleted))

        try await store.deleteRoute(activityID: deleted)
        try await store.deleteRoute(activityID: UUID())

        #expect(try await store.activityIDsWithRoute() == [kept])
    }

    @Test("an activity with a route isn't marked routeless, marks aren't doubled, and saving a route clears the mark")
    func routelessMarks() async throws {
        let container = try TestContainers.make(cloudKitDatabase: .none, isStoredInMemoryOnly: true)
        let store = SwiftDataStore(modelContainer: container)
        let withRoute = UUID(), without = UUID(), later = UUID()
        try await store.saveRoute(route(for: withRoute))

        try await store.markCheckedWithoutRoute([withRoute, without, later])
        try await store.markCheckedWithoutRoute([without])
        #expect(try await store.activityIDsCheckedWithoutRoute() == [without, later])
        #expect(try ModelContext(container).fetch(FetchDescriptor<RoutelessActivityRecord>()).count == 2)

        try await store.saveRoute(route(for: later))
        #expect(try await store.activityIDsCheckedWithoutRoute() == [without])
    }

    @Test("deleting an activity, or a join with its pieces, deletes their routes and marks")
    func deletingActivityDeletesRoute() async throws {
        let store = try makeStore()
        let byID = activity(), bySource = activity(), routeless = activity(), kept = activity()
        let first = activity(start: 1_700_100_000), second = activity(start: 1_700_101_000)
        try await store.upsert([byID, bySource, routeless, kept, first, second])
        let joined = Activity.joined(first, second)
        try await store.saveJoin(joined, components: [first.id, second.id], replacing: [])
        for activity in [byID, bySource, kept, first, second] { try await store.saveRoute(route(for: activity.id)) }
        try await store.markCheckedWithoutRoute([routeless.id])

        try await store.deleteActivity(id: byID.id)
        try await store.deleteActivity(source: bySource.source)
        try await store.deleteActivity(id: routeless.id)
        try await store.deleteActivity(id: joined.id)

        #expect(try await store.activityIDsWithRoute() == [kept.id])
        #expect(try await store.activityIDsCheckedWithoutRoute().isEmpty)
    }

    @Test("activitySources lists every activity with its source and start, join pieces included, newest first")
    func activitySources() async throws {
        let store = try makeStore()
        let health = activity(start: 1_600_000_000), manual = activity(.manual, start: 1_650_000_000)
        let file = activity(.fitFile(URL(fileURLWithPath: "/tmp/run.fit")), start: 1_690_000_000)
        let first = activity(start: 1_700_100_000), second = activity(start: 1_700_101_000)
        try await store.upsert([health, manual, file, first, second])
        let joined = Activity.joined(first, second)
        try await store.saveJoin(joined, components: [first.id, second.id], replacing: [])

        let entries = try await store.activitySources()

        #expect(Set(entries) == [
            ActivitySourceEntry(health), ActivitySourceEntry(manual),
            ActivitySourceEntry(id: file.id, source: .fitFile(URL(string: "file:///tmp/run.fit")!), start: file.start),
            ActivitySourceEntry(first), ActivitySourceEntry(second), ActivitySourceEntry(joined),
        ])
        #expect(entries.count == 6)
        #expect(entries.map(\.start) == entries.map(\.start).sorted(by: >))
        #expect(entries.last?.id == health.id)
    }

    @Test("unmarking removes only the given marks, and ignores ids without one")
    func unmark() async throws {
        let store = try makeStore()
        let kept = UUID(), unmarked = UUID()
        try await store.markCheckedWithoutRoute([kept, unmarked])

        try await store.unmarkCheckedWithoutRoute([unmarked, UUID()])

        #expect(try await store.activityIDsCheckedWithoutRoute() == [kept])
    }

    @Test("a route that can't be decoded reads as none and is deleted, so it is read again")
    func damagedPayload() async throws {
        let container = try TestContainers.make(cloudKitDatabase: .none, isStoredInMemoryOnly: true)
        let store = SwiftDataStore(modelContainer: container)
        let id = UUID()
        let context = ModelContext(container)
        context.insert(ActivityRouteRecord(activityID: id, pointCount: 1, payload: Data([9, 9, 9])))
        try context.save()
        #expect(try await store.activityIDsWithRoute() == [id])

        #expect(try await store.route(activityID: id) == nil)
        #expect(try await store.activityIDsWithRoute().isEmpty)
    }

    @Test("removing duplicates, or every activity, removes their routes and marks")
    func bulkDeletesForgetRoutes() async throws {
        let container = try TestContainers.make(cloudKitDatabase: .none, isStoredInMemoryOnly: true)
        let store = SwiftDataStore(modelContainer: container)
        let source = ActivitySource.healthKit(UUID())
        // Duplicates sharing a source, planted past `upsert` as in the other dedupe tests.
        let context = ModelContext(container)
        let first = Activity(source: source, sport: .running, start: Date(timeIntervalSince1970: 1_700_000_000), duration: 1800)
        let second = Activity(source: source, sport: .running, start: Date(timeIntervalSince1970: 1_700_000_100), duration: 1800)
        context.insert(try ActivityRecord(activity: first))
        context.insert(try ActivityRecord(activity: second))
        try context.save()
        try await store.saveRoute(route(for: first.id))
        try await store.saveRoute(route(for: second.id))

        let removed = try await store.deduplicateActivities()

        #expect(removed.count == 1)
        let keptID = try #require(try await store.activity(source: source)).id
        #expect(try await store.activityIDsWithRoute() == [keptID])

        try await store.markCheckedWithoutRoute([UUID()])
        _ = try await store.deleteAllActivities()
        #expect(try await store.activityIDsWithRoute().isEmpty)
        #expect(try await store.activityIDsCheckedWithoutRoute().isEmpty)
    }

    @Test("routes are written to the local-only store file, not the synced one")
    func routesLiveInTheLocalStore() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "routes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = UUID()
        do {
            let store = SwiftDataStore(modelContainer: try TestContainers.make(cloudKitDatabase: .none, storeDirectory: directory))
            try await store.saveRoute(route(for: id))
            try await store.markCheckedWithoutRoute([UUID()])
        }

        let localSchema = Schema(TrainingPersistenceContainer.localModelTypes)
        let local = try TestContainers.modelContainer(for: localSchema, configurations: [ModelConfiguration(
            "Local", schema: localSchema, url: LegacyStoreMigration.localStoreURL(in: directory), cloudKitDatabase: .none
        )])
        let context = ModelContext(local)
        #expect(try context.fetch(FetchDescriptor<ActivityRouteRecord>()).map(\.activityID) == [id])
        #expect(try context.fetch(FetchDescriptor<RoutelessActivityRecord>()).count == 1)
    }

    @Test("the catch-up pass works against the SwiftData store")
    func catchUpOnSwiftData() async throws {
        struct Reader: ActivityRouteReading {
            let points: [RoutePoint]
            func canReadRoute(for source: ActivitySource) -> Bool { source.hasNaturalKey }
            func readRoute(activityID: UUID, source: ActivitySource) async throws -> ActivityRoute? {
                ActivityRoute(activityID: activityID, points: points)
            }
        }
        let store = try makeStore()
        let health = activity()
        try await store.upsert([health])
        let points = route(for: health.id).points

        let result = try await RouteCatchUp(activityStore: store, routeStore: store, reader: Reader(points: points)).run()

        #expect(result == RouteCatchUpResult(routesSaved: 1))
        #expect(try await store.route(activityID: health.id)?.points == points)
        #expect(try await store.activity(id: health.id)?.geographicBounds == route(for: health.id).geographicBounds)
    }
}

@Suite("RoutePointCoding")
struct RoutePointCodingTests {
    @Test("points round-trip exactly, a missing altitude or accuracy included")
    func roundTrip() throws {
        let points = [
            RoutePoint(latitude: 52.0907, longitude: 5.1214, altitude: 4.25, timestamp: Date(timeIntervalSinceReferenceDate: 812_345_678.125), horizontalAccuracy: 3.5),
            RoutePoint(latitude: -33.9, longitude: -18.4, altitude: nil, timestamp: Date(timeIntervalSinceReferenceDate: 812_345_679), horizontalAccuracy: nil),
        ]

        let data = RoutePointCoding.encode(points)

        #expect(data.count == 5 + 2 * 40)
        #expect(try RoutePointCoding.decode(data) == points)
        #expect(try RoutePointCoding.decode(RoutePointCoding.encode([])) == [])
    }

    @Test("data it didn't write is refused, not misread")
    func refusesForeignData() {
        let valid = RoutePointCoding.encode([
            RoutePoint(latitude: 1, longitude: 2, altitude: 3, timestamp: Date(timeIntervalSinceReferenceDate: 0)),
        ])

        #expect(throws: RoutePointCoding.DecodingError.wrongLength) { try RoutePointCoding.decode(Data()) }
        #expect(throws: RoutePointCoding.DecodingError.wrongLength) { try RoutePointCoding.decode(valid.dropLast()) }
        #expect(throws: RoutePointCoding.DecodingError.wrongLength) { try RoutePointCoding.decode(Data([1, 0])) }
        #expect(throws: RoutePointCoding.DecodingError.unknownVersion(2)) { try RoutePointCoding.decode(Data([2]) + valid.dropFirst()) }
    }
}
