import Foundation
import SwiftData

/// A stand-in for the route model as it was first named in MAC-108, before the rename to
/// `WorkoutTrackRecord`: same entity name, same stored properties. Lets `EntityNumberingTests` write a
/// store the way the Mac app did with that build.
@Model
final class ActivityRouteRecord {
    var activityID: UUID = UUID()
    var pointCount: Int = 0
    @Attribute(.externalStorage) var payload: Data = Data()

    init(activityID: UUID, pointCount: Int, payload: Data) {
        self.activityID = activityID
        self.pointCount = pointCount
        self.payload = payload
    }
}
