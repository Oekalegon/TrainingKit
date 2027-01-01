import Foundation
import SwiftData

/// The persisted default course (TRN-55) and test segment (TRN-67) of one workout template.
///
/// In the synced store: it holds two ids and nothing about where the athlete is, unlike the course it names, which
/// stays on the device (``ZCourseRecord``). Built-in templates aren't stored, so this can't be a field of the template.
///
/// Taking a default off keeps the row with no course, so that the removal syncs as a later setting. Two devices can each
/// make a row for one template; the one modified last counts.
///
/// Every stored property has a default and none is unique, as CloudKit needs. Named with a leading "Z" for the reason
/// ``ZCourseRecord`` is; see ``TrainingPersistenceContainer/modelTypes``.
@Model
public final class ZTemplateCourseRecord {
    /// The template's `WorkoutTemplate.id`.
    public var templateID: UUID = UUID()
    /// The default course's `Course.id`, or `nil` once taken off.
    var courseID: UUID?
    /// The default test segment's `Course.id`, or `nil` for none.
    var segmentID: UUID?
    /// When either was last set.
    var modifiedAt: Date = Date.distantPast

    init(templateID: UUID) {
        self.templateID = templateID
    }
}
