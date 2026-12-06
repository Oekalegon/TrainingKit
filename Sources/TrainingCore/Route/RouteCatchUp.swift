import Foundation

/// Reads the routes of activities imported before routes were (MAC-108): the one-time pass over the
/// existing history, safe to run as often as the app likes.
///
/// Each pass lists the stored activities whose source the reader can serve (see
/// ``ActivityRouteReading/canReadRoute(for:)``) that have neither a stored route nor a "checked
/// without a route" mark (see ``RouteStore``), and for each it reads the route, sets the activity's
/// ``Activity/geographicBounds`` and stores the route; an activity without a route is marked so its
/// source isn't asked again. So a pass that is interrupted (the app is suspended, the task is
/// cancelled, a read fails) loses nothing: the next one picks up the activities still unchecked.
///
/// The activity is updated before its route is stored, so an interruption between the two leaves
/// the activity unchecked and read again, rather than a stored route whose activity never got its
/// bounds. An activity is updated only when it is still in the store, re-read just before the
/// write, so a pass never brings back an activity deleted meanwhile; an edit made between that
/// read and the write could still be overwritten, as with any ``ActivityStore/upsert(_:)``.
///
/// ```swift
/// let catchUp = RouteCatchUp(activityStore: store, routeStore: store, reader: HealthKitRouteReader(healthStore: healthStore))
/// let result = try await catchUp.run(limit: 200)
/// ```
///
/// Only the store is updated: a ``TrainingModel`` holding the activities in memory shows the new
/// bounds once it reloads them.
public struct RouteCatchUp: Sendable {
    private let activityStore: any ActivityStore
    private let routeStore: any RouteStore
    private let reader: any ActivityRouteReading
    private let batchSize: Int

    /// Creates a catch-up pass.
    ///
    /// - Parameters:
    ///   - activityStore: Where the activities are, and where their bounds are written.
    ///   - routeStore: Where the routes and the "checked without a route" marks are kept.
    ///   - reader: Reads a route from the activity's source.
    ///   - batchSize: How many routes are read at once, and written together; treated as `1` when
    ///     not positive. Defaults to `8`.
    public init(
        activityStore: any ActivityStore,
        routeStore: any RouteStore,
        reader: any ActivityRouteReading,
        batchSize: Int = 8
    ) {
        self.activityStore = activityStore
        self.routeStore = routeStore
        self.reader = reader
        self.batchSize = Swift.max(1, batchSize)
    }

    /// The ids of the activities a pass would still check, in the order it checks them.
    ///
    /// - Returns: Activity ids, sorted so successive passes go through them in the same order.
    /// - Throws: Whatever reading the stores throws.
    public func pendingActivityIDs() async throws -> [UUID] {
        try await pending().map(\.id)
    }

    /// Checks the activities that still need it, up to `limit` of them.
    ///
    /// Stops early, without throwing, when the task is cancelled; what was done by then is kept.
    ///
    /// - Parameter limit: The most activities to check in this pass, or `nil` for all of them.
    /// - Returns: What the pass did and how much is left; see ``RouteCatchUpResult/isComplete``.
    /// - Throws: Whatever reading or writing the stores throws. A failed route *read* doesn't throw:
    ///   it is counted in ``RouteCatchUpResult/failed`` and tried again next time.
    @discardableResult
    public func run(limit: Int? = nil) async throws -> RouteCatchUpResult {
        let pending = try await pending()
        let toCheck = pending.prefix(Swift.max(0, limit ?? pending.count))
        var result = RouteCatchUpResult()
        var checked = 0
        var start = toCheck.startIndex
        while start < toCheck.endIndex, !Task.isCancelled {
            let end = toCheck.index(start, offsetBy: batchSize, limitedBy: toCheck.endIndex) ?? toCheck.endIndex
            let batch = Array(toCheck[start..<end])
            try await check(batch, into: &result)
            checked += batch.count
            start = end
        }
        result.remaining = pending.count - checked + result.failed
        return result
    }

    /// The activities still to check, sorted by id.
    private func pending() async throws -> [(id: UUID, source: ActivitySource)] {
        let sources = try await activityStore.activitySources()
        let withRoute = try await routeStore.activityIDsWithRoute()
        let withoutRoute = try await routeStore.activityIDsCheckedWithoutRoute()
        return sources
            .filter { !withRoute.contains($0.key) && !withoutRoute.contains($0.key) && reader.canReadRoute(for: $0.value) }
            .map { (id: $0.key, source: $0.value) }
            .sorted { $0.id.uuidString < $1.id.uuidString }
    }

    private enum Outcome: Sendable {
        case route(ActivityRoute)
        case none(UUID)
        case failed
    }

    /// Reads `batch` concurrently, then writes what was found.
    private func check(_ batch: [(id: UUID, source: ActivitySource)], into result: inout RouteCatchUpResult) async throws {
        let reader = reader
        let outcomes = await withTaskGroup(of: Outcome.self) { group in
            for item in batch {
                group.addTask {
                    do {
                        guard let route = try await reader.readRoute(activityID: item.id, source: item.source) else {
                            return .none(item.id)
                        }
                        return .route(ActivityRoute(activityID: item.id, points: route.points))
                    } catch {
                        return .failed
                    }
                }
            }
            var outcomes: [Outcome] = []
            for await outcome in group { outcomes.append(outcome) }
            return outcomes
        }

        var routes: [ActivityRoute] = []
        var withoutRoute: Set<UUID> = []
        for outcome in outcomes {
            switch outcome {
            case .route(let route): routes.append(route)
            case .none(let id): withoutRoute.insert(id)
            case .failed: result.failed += 1
            }
        }

        // Re-read just before writing, so an activity deleted while its route was read stays deleted.
        let current = try await activityStore.activities(ids: routes.map(\.activityID) + Array(withoutRoute))
        var updated: [Activity] = []
        for route in routes {
            guard var activity = current[route.activityID] else { continue }
            let bounds = route.geographicBounds
            if bounds != nil, activity.geographicBounds != bounds {
                activity.geographicBounds = bounds
                updated.append(activity)
            }
        }
        if !updated.isEmpty {
            try await activityStore.upsert(updated)
        }
        for route in routes where current[route.activityID] != nil {
            try await routeStore.saveRoute(route)
            result.routesSaved += 1
        }
        let stillStored = withoutRoute.filter { current[$0] != nil }
        if !stillStored.isEmpty {
            try await routeStore.markCheckedWithoutRoute(stillStored)
        }
        result.checkedWithoutRoute += stillStored.count
    }
}
