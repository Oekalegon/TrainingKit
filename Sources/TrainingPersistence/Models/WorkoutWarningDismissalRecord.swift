import Foundation
import SwiftData

/// An overlap warning the athlete dismissed (IOS-121) — see `DismissedOverlap`.
///
/// Its own table, so that a re-import, which rewrites an activity's record, can't bring the warning back. Local to
/// the device like the activities, as it names HealthKit workouts. The name sorts after every earlier model's, as
/// ``TrainingPersistenceContainer/modelTypes`` requires.
@Model
public final class WorkoutWarningDismissalRecord {
    /// `DismissedOverlap.first`.
    var firstKey: String = ""
    /// `DismissedOverlap.second`.
    var secondKey: String = ""

    init(firstKey: String, secondKey: String) {
        self.firstKey = firstKey
        self.secondKey = secondKey
    }
}
