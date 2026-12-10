import Foundation
import Testing
import TrainingCore
@testable import TrainingPersistence

@Suite("SwiftData dismissed overlaps")
struct SwiftDataStoreDismissedOverlapTests {
    @Test("a dismissal is stored once and survives a re-import")
    func store() async throws {
        let container = try TestContainers.make(cloudKitDatabase: .none, isStoredInMemoryOnly: true)
        let store = SwiftDataStore(modelContainer: container)
        let overlap = DismissedOverlap(keys: "b", "a")

        try await store.dismissOverlap(overlap)
        try await store.dismissOverlap(DismissedOverlap(keys: "a", "b"))
        try await store.upsert([Activity(source: .healthKit(UUID()), sport: .running, start: .distantPast, duration: 60)])

        #expect(try await store.dismissedOverlaps() == [overlap])
    }
}
