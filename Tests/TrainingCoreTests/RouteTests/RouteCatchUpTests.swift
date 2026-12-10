import Foundation
import Testing
@testable import TrainingCore

/// A reader serving routes from a table, standing in for HealthKit.
private actor StubRouteReader: ActivityRouteReading {
    struct Failure: Error {}

    /// Workout id → its route's points; a workout absent here has no route.
    var routes: [UUID: [RoutePoint]]
    /// Workouts whose read throws.
    var failing: Set<UUID>
    /// Workouts whose read throws `CancellationError`, as a read stopped by cancellation does.
    var cancelled: Set<UUID> = []
    /// Called during each read, before it returns; lets a test change the store mid-pass.
    var onRead: (@Sendable (UUID) async -> Void)?
    private(set) var reads: [UUID] = []

    init(routes: [UUID: [RoutePoint]] = [:], failing: Set<UUID> = []) {
        self.routes = routes
        self.failing = failing
    }

    func setFailing(_ ids: Set<UUID>) { failing = ids }
    func setCancelled(_ ids: Set<UUID>) { cancelled = ids }
    func setOnRead(_ handler: @escaping @Sendable (UUID) async -> Void) { onRead = handler }

    nonisolated func canReadRoute(for source: ActivitySource) -> Bool {
        if case .healthKit = source { true } else { false }
    }

    func readRoute(activityID: UUID, source: ActivitySource) async throws -> ActivityRoute? {
        guard case .healthKit(let workoutID) = source else { return nil }
        reads.append(activityID)
        await onRead?(activityID)
        if failing.contains(workoutID) { throw Failure() }
        if cancelled.contains(workoutID) { throw CancellationError() }
        return routes[workoutID].map { ActivityRoute(activityID: UUID(), points: $0) }
    }
}

@Suite("RouteCatchUp")
struct RouteCatchUpTests {
    private func points(_ latitudes: [Double]) -> [RoutePoint] {
        latitudes.enumerated().map { index, latitude in
            RoutePoint(latitude: latitude, longitude: 5, altitude: nil, timestamp: Date(timeIntervalSince1970: Double(index)))
        }
    }

    private func healthActivity(start: Double = 1_700_000_000) -> (activity: Activity, workoutID: UUID) {
        let workoutID = UUID()
        return (Activity(source: .healthKit(workoutID), sport: .running, start: Date(timeIntervalSince1970: start), duration: 1800), workoutID)
    }

    @Test("a route is stored under the activity's id, and the activity gets its bounds")
    func storesRouteAndBounds() async throws {
        let store = InMemoryStore()
        let (activity, workoutID) = healthActivity()
        try await store.upsert([activity])
        let reader = StubRouteReader(routes: [workoutID: points([52, 53])])

        let result = try await RouteCatchUp(activityStore: store, routeStore: store, reader: reader).run()

        #expect(result == RouteCatchUpResult(routesSaved: 1))
        #expect(result.isComplete)
        #expect(try await store.route(activityID: activity.id) == ActivityRoute(activityID: activity.id, points: points([52, 53])))
        #expect(try await store.activity(id: activity.id)?.geographicBounds
            == GeographicBounds(minLatitude: 52, maxLatitude: 53, minLongitude: 5, maxLongitude: 5))
    }

    @Test("an activity without a route is remembered, left unchanged, and not asked about again")
    func routelessIsRemembered() async throws {
        let store = InMemoryStore()
        let (activity, _) = healthActivity()
        try await store.upsert([activity])
        let reader = StubRouteReader()
        let catchUp = RouteCatchUp(activityStore: store, routeStore: store, reader: reader)

        #expect(try await catchUp.run() == RouteCatchUpResult(checkedWithoutRoute: 1))
        #expect(try await catchUp.run() == RouteCatchUpResult())

        #expect(await reader.reads == [activity.id])
        #expect(try await store.activity(id: activity.id) == activity.withBestEfforts)
        #expect(try await store.activityIDsCheckedWithoutRoute() == [activity.id])
    }

    @Test("a second pass reads nothing that the first stored")
    func repeatIsSafe() async throws {
        let store = InMemoryStore()
        let (activity, workoutID) = healthActivity()
        try await store.upsert([activity])
        let reader = StubRouteReader(routes: [workoutID: points([52])])
        let catchUp = RouteCatchUp(activityStore: store, routeStore: store, reader: reader)

        try await catchUp.run()
        let second = try await catchUp.run()

        #expect(second == RouteCatchUpResult())
        #expect(await reader.reads.count == 1)
    }

    @Test("only activities the reader can serve are checked")
    func skipsOtherSources() async throws {
        let store = InMemoryStore()
        let manual = Activity(source: .manual, sport: .running, start: .now, duration: 600)
        try await store.upsert([manual])
        let reader = StubRouteReader()

        let result = try await RouteCatchUp(activityStore: store, routeStore: store, reader: reader).run()

        #expect(result == RouteCatchUpResult())
        #expect(await reader.reads.isEmpty)
        #expect(try await store.activityIDsCheckedWithoutRoute().isEmpty)
    }

    @Test("a failed read isn't remembered and is tried again on the next pass")
    func failureIsRetried() async throws {
        let store = InMemoryStore()
        let (activity, workoutID) = healthActivity()
        try await store.upsert([activity])
        let reader = StubRouteReader(routes: [workoutID: points([52])], failing: [workoutID])
        let catchUp = RouteCatchUp(activityStore: store, routeStore: store, reader: reader)

        let first = try await catchUp.run()
        #expect(first == RouteCatchUpResult(failed: 1, remaining: 1))
        #expect(!first.isComplete)
        #expect(try await store.activityIDsCheckedWithoutRoute().isEmpty)

        await reader.setFailing([])
        #expect(try await catchUp.run() == RouteCatchUpResult(routesSaved: 1))
    }

    @Test("a limited pass leaves the rest for the next, which picks up where it stopped")
    func limitResumes() async throws {
        let store = InMemoryStore()
        let items = (0..<5).map { _ in healthActivity() }
        try await store.upsert(items.map(\.activity))
        let reader = StubRouteReader(routes: Dictionary(uniqueKeysWithValues: items.map { ($0.workoutID, points([52])) }))
        let catchUp = RouteCatchUp(activityStore: store, routeStore: store, reader: reader, batchSize: 2)

        let pending = try await catchUp.pendingActivityIDs()
        let first = try await catchUp.run(limit: 3)
        #expect(first == RouteCatchUpResult(routesSaved: 3, remaining: 2))
        #expect(try await catchUp.pendingActivityIDs() == Array(pending.dropFirst(3)))

        let second = try await catchUp.run(limit: 3)
        #expect(second == RouteCatchUpResult(routesSaved: 2))
        #expect(Set(await reader.reads) == Set(items.map(\.activity.id)))
        #expect(await reader.reads.count == 5)
    }

    @Test("a cancelled pass stops between batches, keeps what it did, and reports the rest")
    func cancellationKeepsProgress() async throws {
        let store = InMemoryStore()
        let items = (0..<4).map { _ in healthActivity() }
        try await store.upsert(items.map(\.activity))
        let reader = StubRouteReader(routes: Dictionary(uniqueKeysWithValues: items.map { ($0.workoutID, points([52])) }))
        let catchUp = RouteCatchUp(activityStore: store, routeStore: store, reader: reader, batchSize: 1)
        // The pass waits for the go-ahead, so the reader can cancel it from its first read.
        let (go, start) = AsyncStream.makeStream(of: Void.self)
        let task = Task {
            for await _ in go { break }
            return try await catchUp.run()
        }
        await reader.setOnRead { _ in task.cancel() }
        start.yield()
        let result = try await task.value

        #expect(result.routesSaved == 1)
        #expect(result.remaining == 3)
        #expect(try await store.activityIDsWithRoute().count == 1)
    }

    @Test("an activity deleted while its route was read stays deleted, and nothing is stored for it")
    func deletedMeanwhileStaysDeleted() async throws {
        let store = InMemoryStore()
        let (withRoute, routeWorkout) = healthActivity()
        let (routeless, _) = healthActivity()
        try await store.upsert([withRoute, routeless])
        let reader = StubRouteReader(routes: [routeWorkout: points([52])])
        await reader.setOnRead { id in try? await store.deleteActivity(id: id) }

        let result = try await RouteCatchUp(activityStore: store, routeStore: store, reader: reader).run()

        #expect(result == RouteCatchUpResult())
        #expect(try await store.activity(id: withRoute.id) == nil)
        #expect(try await store.activityIDsWithRoute().isEmpty)
        #expect(try await store.activityIDsCheckedWithoutRoute().isEmpty)
    }

    @Test("activities are checked newest first")
    func newestFirst() async throws {
        let store = InMemoryStore()
        let old = healthActivity(start: 1_600_000_000), recent = healthActivity(start: 1_700_000_000), middle = healthActivity(start: 1_650_000_000)
        try await store.upsert([old.activity, recent.activity, middle.activity])
        let catchUp = RouteCatchUp(activityStore: store, routeStore: store, reader: StubRouteReader())

        #expect(try await catchUp.pendingActivityIDs() == [recent.activity.id, middle.activity.id, old.activity.id])
    }

    @Test("a pass removes the routes and marks of activities no longer stored, and nothing else")
    func removesOrphans() async throws {
        let store = InMemoryStore()
        let (kept, _) = healthActivity()
        try await store.upsert([kept])
        try await store.saveRoute(ActivityRoute(activityID: kept.id, points: points([52])))
        let orphanRoute = UUID(), orphanMark = UUID()
        try await store.saveRoute(ActivityRoute(activityID: orphanRoute, points: points([40])))
        try await store.markCheckedWithoutRoute([orphanMark])

        let result = try await RouteCatchUp(activityStore: store, routeStore: store, reader: StubRouteReader()).run()

        #expect(result == RouteCatchUpResult())
        #expect(try await store.activityIDsWithRoute() == [kept.id])
        #expect(try await store.activityIDsCheckedWithoutRoute().isEmpty)
    }

    @Test("a joined activity's bounds grow to enclose its pieces' new bounds")
    func widensJoinedBounds() async throws {
        let store = InMemoryStore()
        let first = healthActivity(start: 1_700_000_000), second = healthActivity(start: 1_700_001_000)
        try await store.upsert([first.activity, second.activity])
        let joined = Activity.joined(first.activity, second.activity)
        try await store.saveJoin(joined, components: [first.activity.id, second.activity.id], replacing: [])
        let reader = StubRouteReader(routes: [first.workoutID: points([52, 52.5]), second.workoutID: points([53])])

        try await RouteCatchUp(activityStore: store, routeStore: store, reader: reader).run()

        let bounds = try #require(try await store.activity(id: joined.id)?.geographicBounds)
        #expect(bounds == GeographicBounds(minLatitude: 52, maxLatitude: 53, minLongitude: 5, maxLongitude: 5))
        let shown = try await store.activities(in: Date.distantPast...Date.distantFuture)
        #expect(shown.map(\.id) == [joined.id])
        #expect(shown.first?.geographicBounds == bounds)
    }

    @Test("a read stopped by cancellation isn't counted as failed, and is left for the next pass")
    func interruptedReadIsNotAFailure() async throws {
        let store = InMemoryStore()
        let (activity, workoutID) = healthActivity()
        try await store.upsert([activity])
        let reader = StubRouteReader(routes: [workoutID: points([52])])
        await reader.setCancelled([workoutID])
        let catchUp = RouteCatchUp(activityStore: store, routeStore: store, reader: reader)

        let result = try await catchUp.run()

        #expect(result == RouteCatchUpResult(remaining: 1))
        #expect(try await catchUp.pendingActivityIDs() == [activity.id])
    }

    @Test("forgetting the checks lets the next pass ask again about activities marked without a route")
    func forgetChecks() async throws {
        let store = InMemoryStore()
        let (activity, workoutID) = healthActivity()
        try await store.upsert([activity])
        let reader = StubRouteReader()
        let catchUp = RouteCatchUp(activityStore: store, routeStore: store, reader: reader)
        #expect(try await catchUp.run() == RouteCatchUpResult(checkedWithoutRoute: 1))
        #expect(try await catchUp.pendingActivityIDs().isEmpty)

        try await catchUp.forgetChecksWithoutRoute()
        let withAccess = RouteCatchUp(activityStore: store, routeStore: store, reader: StubRouteReader(routes: [workoutID: points([52])]))

        #expect(try await withAccess.run() == RouteCatchUpResult(routesSaved: 1))
    }
}
