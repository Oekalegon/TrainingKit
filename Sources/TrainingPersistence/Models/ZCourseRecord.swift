import Foundation
import SwiftData
import TrainingCore

/// The persisted row for one ``Course`` (IOS-156), in the local-only store, or what is left of one that was deleted.
///
/// A course is where the athlete is going to be, so this model is in ``TrainingPersistenceContainer/localModelTypes``
/// and never syncs. The summary's fields are columns, so a list of courses is read without decoding any line; the
/// points are a payload in ``CoursePointCoding``'s binary form, in external storage as a long course runs to tens of
/// kilobytes. A deleted course keeps its row with ``deletedAt`` set and the payload emptied, so the delete can be passed
/// on to another device (``CourseDeletion``).
///
/// Every stored property has a default and none is `@Attribute(.unique)`, as for the other records; ``SwiftDataStore``
/// keeps one row per course by looking it up before inserting.
///
/// **Named with a leading "Z"** so that it sorts after every model that existed before it: Core Data numbers entities
/// alphabetically, and a new name in the middle renumbers the existing ones, which breaks the upgrade of a store whose
/// CloudKit mirror metadata carries the old numbers. See ``TrainingPersistenceContainer/modelTypes``.
@Model
public final class ZCourseRecord {
    /// The course's ``Course/id``.
    public var id: UUID = UUID()
    /// The course's ``Course/name``.
    var name: String = ""
    /// The course's ``Course/source``, by its raw value.
    var sourceRawValue: String = CourseSource.gpx.rawValue
    /// The course's ``Course/modifiedAt``.
    var modifiedAt: Date = Date.distantPast
    /// The course's ``Course/distanceMeters``, kept so the summary needs no decoding.
    var distanceMeters: Double = 0
    /// How many points ``payload`` holds.
    var pointCount: Int = 0
    /// The points, encoded by ``CoursePointCoding``; empty for a deleted course.
    @Attribute(.externalStorage) var payload: Data = Data()
    /// When the course was deleted, or `nil` for a course that is there.
    var deletedAt: Date?

    init(id: UUID) {
        self.id = id
    }
}

extension ZCourseRecord {
    /// Replaces everything with `course`'s, and clears a deletion.
    ///
    /// - Parameter course: The course to store; its id is this record's.
    func update(from course: Course) {
        name = course.name
        sourceRawValue = course.source.rawValue
        modifiedAt = course.modifiedAt
        distanceMeters = course.distanceMeters
        pointCount = course.points.count
        payload = CoursePointCoding.encode(course.points)
        deletedAt = nil
    }

    /// Marks the course deleted at `date` and drops its points.
    ///
    /// - Parameter date: When it was deleted.
    func markDeleted(at date: Date) {
        deletedAt = date
        payload = Data()
        pointCount = 0
    }

    /// The course's source, ``CourseSource/gpx`` for a raw value this version doesn't know.
    private var source: CourseSource { CourseSource(rawValue: sourceRawValue) ?? .gpx }

    /// The summary, read from the columns.
    var summary: CourseSummary {
        CourseSummary(
            id: id, name: name, source: source, modifiedAt: modifiedAt, distanceMeters: distanceMeters,
            pointCount: pointCount
        )
    }

    /// Decodes the payload back into the course.
    ///
    /// - Throws: ``CoursePointCoding/DecodingError`` when the payload is damaged.
    func toCourse() throws -> Course {
        Course(id: id, name: name, points: try CoursePointCoding.decode(payload), source: source, modifiedAt: modifiedAt)
    }
}
