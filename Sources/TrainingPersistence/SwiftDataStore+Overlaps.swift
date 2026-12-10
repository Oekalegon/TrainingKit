import TrainingCore
import Foundation
import SwiftData

/// The dismissed overlap warnings (IOS-121).
extension SwiftDataStore {
    /// See `ActivityStore/dismissedOverlaps()`.
    public func dismissedOverlaps() async throws -> Set<DismissedOverlap> {
        Set(try modelContext.fetch(FetchDescriptor<WorkoutWarningDismissalRecord>()).map {
            DismissedOverlap(keys: $0.firstKey, $0.secondKey)
        })
    }

    /// See `ActivityStore/dismissOverlap(_:)`.
    public func dismissOverlap(_ overlap: DismissedOverlap) async throws {
        guard try await !dismissedOverlaps().contains(overlap) else { return }
        modelContext.insert(WorkoutWarningDismissalRecord(firstKey: overlap.first, secondKey: overlap.second))
        try modelContext.save()
    }
}
