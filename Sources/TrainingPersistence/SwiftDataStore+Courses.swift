import Foundation
import SwiftData
import TrainingCore

/// The ``CourseStore`` conformance (IOS-156): courses and their deletions in ``ZCourseRecord``, in the local-only store.
extension SwiftDataStore: CourseStore {
    /// See `CourseStore/saveCourse(_:)`.
    public func saveCourse(_ course: Course) async throws {
        if let existing = try fetchCourseRecord(id: course.id) {
            existing.update(from: course)
        } else {
            let record = ZCourseRecord(id: course.id)
            record.update(from: course)
            modelContext.insert(record)
        }
        try modelContext.save()
    }

    /// See `CourseStore/course(id:)`. A course whose points can't be decoded (damaged, or written by a newer version)
    /// is logged and reads as none; unlike a route it can't be read again from a source, so the row is kept.
    public func course(id: UUID) async throws -> Course? {
        guard let record = try fetchCourseRecord(id: id), record.deletedAt == nil else { return nil }
        do {
            return try record.toCourse()
        } catch let error as CoursePointCoding.DecodingError {
            Logging.persistence.error(
                "course \(id, privacy: .public) can't be decoded (\(String(describing: error), privacy: .public))"
            )
            return nil
        }
    }

    /// See `CourseStore/courseSummaries()`. Reads the columns only, never a payload.
    public func courseSummaries() async throws -> [CourseSummary] {
        var descriptor = FetchDescriptor<ZCourseRecord>(predicate: #Predicate { $0.deletedAt == nil })
        descriptor.propertiesToFetch = [\.id, \.name, \.sourceRawValue, \.modifiedAt, \.distanceMeters, \.pointCount]
        return try modelContext.fetch(descriptor).map(\.summary)
    }

    /// See `CourseStore/deleteCourse(id:at:)`.
    public func deleteCourse(id: UUID, at date: Date) async throws {
        if let existing = try fetchCourseRecord(id: id) {
            existing.markDeleted(at: date)
        } else {
            let record = ZCourseRecord(id: id)
            record.markDeleted(at: date)
            modelContext.insert(record)
        }
        try modelContext.save()
    }

    /// See `CourseStore/courseDeletions()`.
    public func courseDeletions() async throws -> [CourseDeletion] {
        var descriptor = FetchDescriptor<ZCourseRecord>(predicate: #Predicate { $0.deletedAt != nil })
        descriptor.propertiesToFetch = [\.id, \.deletedAt]
        return try modelContext.fetch(descriptor).compactMap { record in
            record.deletedAt.map { CourseDeletion(id: record.id, deletedAt: $0) }
        }
    }

    private func fetchCourseRecord(id: UUID) throws -> ZCourseRecord? {
        let descriptor = FetchDescriptor<ZCourseRecord>(predicate: #Predicate { $0.id == id })
        return try modelContext.fetch(descriptor).first
    }
}
