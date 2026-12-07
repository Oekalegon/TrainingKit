import Foundation

/// Routes of completed activities (MAC-108), through ``StoreSet/routeStore``.
extension TrainingModel {
    /// The route stored for the activity with this id.
    ///
    /// - Parameter activityID: The ``Activity/id`` to look up.
    /// - Returns: The route, or `nil` when there is none or ``StoreSet/routeStore`` is `nil`.
    /// - Throws: Whatever the route store throws.
    public func route(activityID: UUID) async throws -> ActivityRoute? {
        try await stores.routeStore?.route(activityID: activityID)
    }

    /// Runs a ``RouteCatchUp`` pass over the stored activities, queued with the imports, then
    /// reloads ``activities`` so the bounds it set show.
    ///
    /// Queued like ``importActivities(from:asOf:)``: an import stores a workout's route before its
    /// activity, and the pass removes routes whose activity isn't stored, so the two must not
    /// overlap. Bounds don't affect training load, so nothing is recomputed. A pass holds the
    /// queue until it finishes, so a `limit` keeps an import from waiting long behind it.
    ///
    /// - Parameters:
    ///   - reader: Reads routes from the activities' source, e.g. `HealthKitRouteReader`.
    ///   - limit: The most activities to check in this pass, or `nil` for all of them.
    /// - Returns: What the pass did, or `nil` when ``StoreSet/routeStore`` is `nil` and there is
    ///   nowhere to keep routes.
    /// - Throws: Whatever the pass or the reload throws; see ``RouteCatchUp/run(limit:)``.
    @discardableResult
    public func catchUpRoutes(using reader: any ActivityRouteReading, limit: Int? = nil) async throws -> RouteCatchUpResult? {
        guard let routeStore = stores.routeStore else { return nil }
        let catchUp = RouteCatchUp(activityStore: stores.activityStore, routeStore: routeStore, reader: reader)
        var result: RouteCatchUpResult?
        try await runQueued {
            let passResult = try await catchUp.run(limit: limit)
            result = passResult
            if passResult.routesSaved > 0, let range = self.loadedRange {
                self.activities = try await self.stores.activityStore.activities(in: range)
            }
        }
        return result
    }

    /// Forgets every "checked without a route" mark (see ``RouteCatchUp/forgetChecksWithoutRoute()``),
    /// queued with the imports. Call it after asking for route access again.
    ///
    /// - Throws: Whatever the route store throws. Does nothing when ``StoreSet/routeStore`` is `nil`.
    public func forgetRouteChecks() async throws {
        guard let routeStore = stores.routeStore else { return }
        let catchUp = RouteCatchUp(activityStore: stores.activityStore, routeStore: routeStore, reader: NoRouteReader())
        try await runQueued { try await catchUp.forgetChecksWithoutRoute() }
    }
}

/// A reader that serves nothing, for a ``RouteCatchUp`` used only to forget its marks.
private struct NoRouteReader: ActivityRouteReading {
    func canReadRoute(for source: ActivitySource) -> Bool { false }
    func readRoute(activityID: UUID, source: ActivitySource) async throws -> ActivityRoute? { nil }
}
