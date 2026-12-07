import Foundation

/// Reads the routes of activities imported before routes were (MAC-108): the one-time pass over the
/// existing history, safe to run as often as the app likes.
///
/// Each pass lists the stored activities whose source the reader can serve (see
/// ``ActivityRouteReading/canReadRoute(for:)``) that have neither a stored route nor a "checked
/// without a route" mark (see ``RouteStore``), newest first, and for each it reads the route, sets
/// the activity's ``Activity/geographicBounds`` and stores the route; an activity without a route is
/// marked so its source isn't asked again. So a pass that is interrupted (the app is suspended, the
/// task is cancelled, a read fails) loses nothing: the next one picks up the activities still
/// unchecked. When a piece of a joined activity gets bounds, the joined activity's bounds are
/// widened to match, since that is the activity ``ActivityStore/activities(in:)`` shows.
///
/// The activity is updated before its route is stored, so an interruption between the two leaves
/// the activity unchecked and read again, rather than a stored route whose activity never got its
/// bounds. An activity is updated only when it is still in the store, re-read just before the
/// write, so a pass never brings back an activity deleted meanwhile.
///
/// Each pass also removes routes and marks whose activity is no longer in the store (an import
/// whose activity was then not kept, a failed write). That is only safe while no import is
/// running, since an import stores a workout's route before its activity: run passes through
/// ``TrainingModel/catchUpRoutes(using:limit:)``, which queues them with the imports and then
/// shows the new bounds, rather than calling ``run(limit:)`` alongside an import.
///
/// ```swift
/// let result = try await model.catchUpRoutes(using: HealthKitRouteReader(healthStore: healthStore), limit: 200)
/// ```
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
    /// - Returns: Activity ids, newest activity first.
    /// - Throws: Whatever reading the stores throws.
    public func pendingActivityIDs() async throws -> [UUID] {
        try await pending().map(\.id)
    }

    /// Forgets every "checked without a route" mark, so the next pass asks each source again.
    ///
    /// Call it after asking for route access again: a source that wasn't allowed to share a route
    /// may have answered "no route" (HealthKit doesn't say when read access was refused), and those
    /// activities would otherwise never be asked again.
    ///
    /// - Throws: Whatever reading or writing the route store throws.
    public func forgetChecksWithoutRoute() async throws {
        try await routeStore.unmarkCheckedWithoutRoute(routeStore.activityIDsCheckedWithoutRoute())
    }

    /// Checks the activities that still need it, newest first, up to `limit` of them.
    ///
    /// Stops early, without throwing, when the task is cancelled; what was done by then is kept.
    /// First removes routes and marks whose activity is gone (see the type's discussion).
    ///
    /// - Parameter limit: The most activities to check in this pass, or `nil` for all of them.
    /// - Returns: What the pass did and how much is left; see ``RouteCatchUpResult/isComplete``.
    /// - Throws: Whatever reading or writing the stores throws. A failed route *read* doesn't throw:
    ///   it is counted in ``RouteCatchUpResult/failed`` and tried again next time.
    @discardableResult
    public func run(limit: Int? = nil) async throws -> RouteCatchUpResult {
        let pending = try await pending(removingOrphans: true)
        let toCheck = pending.prefix(Swift.max(0, limit ?? pending.count))
        var result = RouteCatchUpResult()
        var interrupted = 0
        var checked = 0
        var start = toCheck.startIndex
        while start < toCheck.endIndex, !Task.isCancelled {
            let end = toCheck.index(start, offsetBy: batchSize, limitedBy: toCheck.endIndex) ?? toCheck.endIndex
            let batch = Array(toCheck[start..<end])
            interrupted += try await check(batch, into: &result)
            checked += batch.count
            start = end
        }
        result.remaining = pending.count - checked + result.failed + interrupted
        return result
    }

    /// The activities still to check, newest first; with `removingOrphans`, routes and marks whose
    /// activity is no longer stored are deleted on the way.
    private func pending(removingOrphans: Bool = false) async throws -> [ActivitySourceEntry] {
        let entries = try await activityStore.activitySources()
        var withRoute = try await routeStore.activityIDsWithRoute()
        var withoutRoute = try await routeStore.activityIDsCheckedWithoutRoute()
        if removingOrphans {
            let stored = Set(entries.map(\.id))
            let orphanRoutes = withRoute.subtracting(stored)
            let orphanMarks = withoutRoute.subtracting(stored)
            for id in orphanRoutes { try await routeStore.deleteRoute(activityID: id) }
            if !orphanMarks.isEmpty { try await routeStore.unmarkCheckedWithoutRoute(orphanMarks) }
            if !orphanRoutes.isEmpty || !orphanMarks.isEmpty {
                Logging.dataImport.info(
                    "RouteCatchUp removed \(orphanRoutes.count, privacy: .public) routes and \(orphanMarks.count, privacy: .public) marks of activities no longer stored"
                )
            }
            withRoute.subtract(orphanRoutes)
            withoutRoute.subtract(orphanMarks)
        }
        return entries.filter {
            !withRoute.contains($0.id) && !withoutRoute.contains($0.id) && reader.canReadRoute(for: $0.source)
        }
    }

    private enum Outcome: Sendable {
        case route(ActivityRoute)
        case none(UUID)
        case failed
        /// The read was stopped by the pass's cancellation: neither a failure nor checked.
        case interrupted
    }

    /// Reads `batch` concurrently, then writes what was found.
    ///
    /// - Returns: How many reads the pass's cancellation interrupted.
    private func check(_ batch: [ActivitySourceEntry], into result: inout RouteCatchUpResult) async throws -> Int {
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
                        return error is CancellationError || Task.isCancelled ? .interrupted : .failed
                    }
                }
            }
            var outcomes: [Outcome] = []
            for await outcome in group { outcomes.append(outcome) }
            return outcomes
        }

        var routes: [ActivityRoute] = []
        var withoutRoute: Set<UUID> = []
        var interrupted = 0
        for outcome in outcomes {
            switch outcome {
            case .route(let route): routes.append(route)
            case .none(let id): withoutRoute.insert(id)
            case .failed: result.failed += 1
            case .interrupted: interrupted += 1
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
            try await widenJoins(containing: updated.map(\.id))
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
        return interrupted
    }

    /// Gives each joined activity that one of `pieceIDs` belongs to the bounds enclosing all its
    /// pieces' bounds, when that changes them.
    private func widenJoins(containing pieceIDs: [UUID]) async throws {
        var seen: Set<UUID> = []
        var changed: [Activity] = []
        for pieceID in pieceIDs {
            guard var joined = try await activityStore.joinedActivity(containing: pieceID),
                  seen.insert(joined.id).inserted else { continue }
            let bounds = try await activityStore.components(ofJoinedActivity: joined.id)
                .compactMap(\.geographicBounds)
                .reduce(nil as GeographicBounds?) { $0?.union($1) ?? $1 }
            guard let bounds, bounds != joined.geographicBounds else { continue }
            joined.geographicBounds = bounds
            changed.append(joined)
        }
        if !changed.isEmpty {
            try await activityStore.upsert(changed)
        }
    }
}
