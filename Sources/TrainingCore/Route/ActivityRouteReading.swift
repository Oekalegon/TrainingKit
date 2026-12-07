import Foundation

/// Reads the route of an activity that is already stored, from the place it was imported from
/// (MAC-108). The seam ``RouteCatchUp`` reads through: `HealthKitRouteReader` in `TrainingHealthKit`
/// reads HealthKit's workout routes, and tests pass a stub.
public protocol ActivityRouteReading: Sendable {
    /// Whether this reader can look up the route of an activity from `source`. ``RouteCatchUp``
    /// never asks about any other activity.
    ///
    /// - Parameter source: The activity's ``Activity/source``.
    func canReadRoute(for source: ActivitySource) -> Bool

    /// The route recorded for the activity, or `nil` when its source has none.
    ///
    /// - Parameters:
    ///   - activityID: The stored activity's ``Activity/id``, to put in the route's
    ///     ``ActivityRoute/activityID``.
    ///   - source: The activity's ``Activity/source``, one ``canReadRoute(for:)`` accepted.
    /// - Returns: The route, or `nil` when the source has no route for this activity. Return `nil`
    ///   only when that is known: ``RouteCatchUp`` remembers it and doesn't ask again.
    /// - Throws: When the route couldn't be read (the source is unavailable, access was refused);
    ///   ``RouteCatchUp`` tries again on its next pass.
    func readRoute(activityID: UUID, source: ActivitySource) async throws -> ActivityRoute?
}
