import Foundation
import SwiftData
import Testing
@testable import TrainingPersistence
import TrainingCore

@Suite("SwiftDataStore courses (IOS-156)")
struct SwiftDataCourseStoreTests {
    private func makeStore() throws -> (ModelContainer, SwiftDataStore) {
        let container = try TestContainers.make(cloudKitDatabase: .none, isStoredInMemoryOnly: true)
        return (container, SwiftDataStore(modelContainer: container))
    }

    private func course(id: UUID = UUID(), name: String = "Loop", count: Int = 3) -> Course {
        var points: [CoursePoint] = []
        for index in 0..<count {
            let altitude: Double? = index == 1 ? nil : 2.5 + Double(index)
            points.append(CoursePoint(latitude: 52 + Double(index) / 1000, longitude: 5.1, altitude: altitude))
        }
        return Course(id: id, name: name, points: points, source: .drawn, modifiedAt: Date(timeIntervalSinceReferenceDate: 800_000_000))
    }

    @Test("a template's default course is stored, synced, and taken off again")
    func templateDefaults() async throws {
        #expect(TrainingPersistenceContainer.syncedModelTypes.contains { $0 == ZTemplateCourseRecord.self })
        let container = try TrainingPersistenceContainer.make(cloudKitDatabase: .none, isStoredInMemoryOnly: true)
        let store = SwiftDataStore(modelContainer: container)
        let template = UUID(), course = UUID()

        try await store.setTemplateCourseDefault(course, forTemplate: template, at: .now)
        #expect(try await store.templateCourseDefaults() == [template: course])

        try await store.setTemplateCourseDefault(nil, forTemplate: template, at: .now)
        #expect(try await store.templateCourseDefaults().isEmpty)
    }

    private func rows(_ container: ModelContainer) throws -> [ZCourseRecord] {
        try ModelContext(container).fetch(FetchDescriptor<ZCourseRecord>())
    }

    @Test("the points survive the binary coding, a missing height included, and other data is refused")
    func coding() throws {
        let points = course().points
        #expect(try CoursePointCoding.decode(CoursePointCoding.encode(points)) == points)
        #expect(try CoursePointCoding.decode(CoursePointCoding.encode([])) == [])
        var wrongVersion = CoursePointCoding.encode(points)
        wrongVersion[0] = 9
        #expect(throws: CoursePointCoding.DecodingError.unknownVersion(9)) { try CoursePointCoding.decode(wrongVersion) }
        #expect(throws: CoursePointCoding.DecodingError.wrongLength) {
            try CoursePointCoding.decode(CoursePointCoding.encode(points).dropLast())
        }
        #expect(throws: CoursePointCoding.DecodingError.wrongLength) { try CoursePointCoding.decode(Data()) }
    }

    @Test("a saved course reads back exactly, and saving again replaces it in one row")
    func saveFetchReplace() async throws {
        let (container, store) = try makeStore()
        let id = UUID()
        try await store.saveCourse(course(id: id))
        #expect(try await store.course(id: id) == course(id: id))

        try await store.saveCourse(course(id: id, name: "Longer", count: 5))
        #expect(try await store.course(id: id) == course(id: id, name: "Longer", count: 5))
        #expect(try rows(container).count == 1)
        #expect(try await store.course(id: UUID()) == nil)
        #expect(try await store.courseSummaries() == [course(id: id, name: "Longer", count: 5).summary])
    }

    @Test("a deleted course is gone from the list but its deletion is kept, and saving it again brings it back")
    func deleteAndRestore() async throws {
        let (container, store) = try makeStore()
        let kept = course(name: "Kept"), deleted = course(name: "Deleted")
        try await store.saveCourse(kept)
        try await store.saveCourse(deleted)
        let when = Date(timeIntervalSinceReferenceDate: 800_000_100)
        try await store.deleteCourse(id: deleted.id, at: when)

        #expect(try await store.course(id: deleted.id) == nil)
        #expect(try await store.courseSummaries().map(\.id) == [kept.id])
        #expect(try await store.courseDeletions() == [CourseDeletion(id: deleted.id, deletedAt: when)])
        #expect(try rows(container).first { $0.id == deleted.id }?.payload.isEmpty == true)

        try await store.saveCourse(deleted)
        #expect(try await store.course(id: deleted.id) == deleted)
        #expect(try await store.courseDeletions().isEmpty)
        #expect(try rows(container).count == 2)
    }

    @Test("deleting a course this device never had is remembered")
    func deleteUnknown() async throws {
        let (_, store) = try makeStore()
        let id = UUID(), when = Date(timeIntervalSinceReferenceDate: 800_000_000)
        try await store.deleteCourse(id: id, at: when)
        #expect(try await store.courseDeletions() == [CourseDeletion(id: id, deletedAt: when)])
        #expect(try await store.courseSummaries().isEmpty)
    }

    @Test("a course whose points can't be decoded reads as none and its row is kept")
    func damaged() async throws {
        let (container, store) = try makeStore()
        let saved = course()
        try await store.saveCourse(saved)
        let context = ModelContext(container)
        let record = try #require(try context.fetch(FetchDescriptor<ZCourseRecord>()).first)
        record.payload = Data([9, 0])
        try context.save()

        #expect(try await store.course(id: saved.id) == nil)
        #expect(try await store.courseSummaries().map(\.id) == [saved.id])
    }

    @Test("the course record is in the local-only store")
    func localOnly() {
        #expect(TrainingPersistenceContainer.localModelTypes.contains { $0 == ZCourseRecord.self })
        #expect(!TrainingPersistenceContainer.syncedModelTypes.contains { $0 == ZCourseRecord.self })
    }

    @Test("a template's course and test segment are set apart from each other")
    func segmentBesideCourse() async throws {
        let store = SwiftDataStore(modelContainer: try TrainingPersistenceContainer.make(
            cloudKitDatabase: .none, isStoredInMemoryOnly: true
        ))
        let (template, course, segment) = (UUID(), UUID(), UUID())
        try await store.setTemplateCourseDefault(course, forTemplate: template, at: .now)
        try await store.setTemplateTestSegment(segment, forTemplate: template, at: .now)
        #expect(try await store.templateCourseDefaults() == [template: course])
        #expect(try await store.templateTestSegments() == [template: segment])

        try await store.setTemplateCourseDefault(nil, forTemplate: template, at: .now)
        #expect(try await store.templateCourseDefaults().isEmpty)
        #expect(try await store.templateTestSegments() == [template: segment])
    }
}
