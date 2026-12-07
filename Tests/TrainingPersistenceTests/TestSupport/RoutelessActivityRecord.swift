import Foundation
import SwiftData

/// A stand-in for the "checked without a route" model as it was first named in MAC-108, before the
/// rename to `WorkoutTracklessRecord`: same entity name, same stored properties. See
/// ``ActivityRouteRecord``.
@Model
final class RoutelessActivityRecord {
    var activityID: UUID = UUID()
    var checkedAt: Date = Date(timeIntervalSince1970: 0)

    init(activityID: UUID, checkedAt: Date) {
        self.activityID = activityID
        self.checkedAt = checkedAt
    }
}
