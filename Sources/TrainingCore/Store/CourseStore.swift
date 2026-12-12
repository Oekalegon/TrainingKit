import Foundation

/// Where ``Course``s are kept (IOS-156).
///
/// Courses are where the athlete is going to be, so a persisting store keeps them on the device and out of iCloud, as
/// it does routes. A deleted course is remembered as a ``CourseDeletion`` so the delete can be passed on to the
/// athlete's other device; saving a course with that id again forgets the deletion.
public protocol CourseStore: Sendable {
    /// Adds `course`, or replaces the stored course with its id, and forgets any deletion of that id.
    ///
    /// - Parameter course: The course to save.
    func saveCourse(_ course: Course) async throws

    /// The course with id `id`, or `nil` when there is none (never saved, or deleted).
    ///
    /// - Parameter id: The course's id.
    func course(id: UUID) async throws -> Course?

    /// Every stored course without its points, in no guaranteed order.
    func courseSummaries() async throws -> [CourseSummary]

    /// Deletes the course with id `id` and remembers the deletion. Remembers it also when there is no such course,
    /// so a delete passed on from another device sticks.
    ///
    /// - Parameters:
    ///   - id: The course's id.
    ///   - date: When it was deleted.
    func deleteCourse(id: UUID, at date: Date) async throws

    /// The deletions remembered, in no guaranteed order.
    func courseDeletions() async throws -> [CourseDeletion]
}

/// What the ``TrainingModel``'s course functions throw.
public enum CourseStoreError: Error, Sendable, Equatable {
    /// The model's ``StoreSet`` has no ``CourseStore``.
    case notConfigured
    /// There is no course with the id given.
    case notFound
    /// The course has fewer than two points with a valid coordinate, so there is no line to run.
    case tooFewPoints
}
