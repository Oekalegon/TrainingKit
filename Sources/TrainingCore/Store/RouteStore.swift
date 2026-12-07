import Foundation

/// Storage contract for the routes of completed activities (MAC-108).
///
/// A route is health information (App Store guideline 5.1.3(ii)), so an implementation must keep it
/// on the device: `SwiftDataStore` puts it in the local-only store, never the CloudKit-synced one.
/// There is at most one route per activity, keyed by ``ActivityRoute/activityID``.
///
/// The store also remembers which activities were checked at their source and found to have no
/// route (an indoor session, a workout recorded without GPS), so ``RouteCatchUp`` doesn't ask the
/// source again on every pass. Saving a route for such an activity clears that mark.
///
/// Deleting an activity from the same store (``ActivityStore/deleteActivity(id:)``,
/// ``ActivityStore/deleteActivity(source:)``) deletes its route and its mark too, in
/// ``InMemoryStore`` and `SwiftDataStore`.
public protocol RouteStore: Sendable {
    /// Stores `route`, replacing any route already stored for its activity, and clears the
    /// activity's "checked without a route" mark.
    ///
    /// - Parameter route: The route to store.
    func saveRoute(_ route: ActivityRoute) async throws

    /// The route stored for the activity with this id, or `nil` when there is none.
    ///
    /// - Parameter activityID: The ``Activity/id`` to look up.
    func route(activityID: UUID) async throws -> ActivityRoute?

    /// The ids of every activity that has a stored route, without loading the points.
    func activityIDsWithRoute() async throws -> Set<UUID>

    /// Removes the route stored for the activity with this id, if any. Its "checked without a route"
    /// mark is left as it is.
    ///
    /// - Parameter activityID: The ``Activity/id`` whose route to remove.
    func deleteRoute(activityID: UUID) async throws

    /// The ids of the activities marked as checked at their source and found to have no route.
    func activityIDsCheckedWithoutRoute() async throws -> Set<UUID>

    /// Marks these activities as checked at their source and found to have no route. Marking an
    /// activity twice is harmless; an activity that has a stored route is left unmarked.
    ///
    /// - Parameter activityIDs: The ``Activity/id``s to mark.
    func markCheckedWithoutRoute(_ activityIDs: Set<UUID>) async throws

    /// Removes the "checked without a route" mark of these activities, so the next
    /// ``RouteCatchUp`` pass asks their source again. Ids without a mark are ignored.
    ///
    /// ``RouteCatchUp/forgetChecksWithoutRoute()`` calls it for every mark, for when route access
    /// may have changed; ``RouteCatchUp/run(limit:)`` calls it for marks whose activity is gone.
    ///
    /// - Parameter activityIDs: The ``Activity/id``s to unmark.
    func unmarkCheckedWithoutRoute(_ activityIDs: Set<UUID>) async throws
}
