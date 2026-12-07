import Foundation
import SwiftData
import TrainingCore

/// The persisted row for one `ActivityRoute` (MAC-108), in the local-only store.
///
/// A route is health information, so this model is in
/// ``TrainingPersistenceContainer/localModelTypes`` and never syncs. Like ``ActivityRecord`` it has a
/// queryable `activityID` and an opaque payload, here the points in `RoutePointCoding`'s binary
/// form, kept in external storage since a long workout's route runs to hundreds of kilobytes.
///
/// Every stored property has a default and none is `@Attribute(.unique)`, as for the other records;
/// ``SwiftDataStore`` keeps one row per activity by looking it up before inserting.
///
/// Named "track", not "route" (it was briefly `ActivityRouteRecord`), so
/// that it sorts after every model that existed before it: Core Data numbers entities alphabetically,
/// and a new name in the middle renumbers existing entities, which breaks the upgrade of a store whose
/// CloudKit mirror metadata carries the old numbers. See ``TrainingPersistenceContainer/modelTypes``.
@Model
public final class WorkoutTrackRecord {
    /// The route's `ActivityRoute/activityID`.
    public var activityID: UUID = UUID()
    /// How many points ``payload`` holds, so the count is readable without decoding.
    var pointCount: Int = 0
    /// The points, encoded by `RoutePointCoding`.
    @Attribute(.externalStorage) var payload: Data = Data()

    init(activityID: UUID, pointCount: Int, payload: Data) {
        self.activityID = activityID
        self.pointCount = pointCount
        self.payload = payload
    }
}

extension WorkoutTrackRecord {
    /// Creates a record by encoding `route`.
    ///
    /// - Parameter route: The route to persist.
    convenience init(route: ActivityRoute) {
        self.init(activityID: route.activityID, pointCount: route.points.count, payload: RoutePointCoding.encode(route.points))
    }

    /// Decodes the payload back into the route.
    ///
    /// - Throws: `RoutePointCoding/DecodingError` when the payload is damaged.
    func toRoute() throws -> ActivityRoute {
        ActivityRoute(activityID: activityID, points: try RoutePointCoding.decode(payload))
    }

    /// Replaces the points with `route`'s.
    ///
    /// - Parameter route: The route to update this record from; its activity id is this record's.
    func update(from route: ActivityRoute) {
        pointCount = route.points.count
        payload = RoutePointCoding.encode(route.points)
    }
}
