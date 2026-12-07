import Foundation
import SwiftData

/// Marks an activity whose source was checked for a route and had none (MAC-108), so
/// `RouteCatchUp` doesn't ask HealthKit again on every pass. See ``SwiftDataStore/markCheckedWithoutRoute(_:)``.
///
/// In the local-only store, like the routes themselves.
///
/// Named to sort after every model that existed before it, like ``WorkoutTrackRecord``; see
/// ``TrainingPersistenceContainer/modelTypes`` for why.
@Model
public final class WorkoutTracklessRecord {
    /// The `Activity/id` that was checked.
    public var activityID: UUID = UUID()
    /// When it was checked. Not read by any query; kept for diagnostics only.
    var checkedAt: Date = Date(timeIntervalSince1970: 0)

    init(activityID: UUID, checkedAt: Date) {
        self.activityID = activityID
        self.checkedAt = checkedAt
    }
}
