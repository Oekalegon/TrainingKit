import Foundation

/// Dismissing overlap warnings (IOS-121).
extension TrainingModel {
    /// Dismisses the warning about this pair of activities: ``overlapAdvice`` leaves it out from now on. Like the
    /// activities themselves it is stored on this device only. Nothing is changed on the activities, so nothing is
    /// recomputed. Serialized with imports through the same queue.
    ///
    /// A no-op when either activity isn't stored.
    ///
    /// - Parameters:
    ///   - firstID: One activity of the pair.
    ///   - secondID: The other one.
    /// - Throws: Whatever the activity store throws.
    public func dismissOverlap(_ firstID: UUID, _ secondID: UUID) async throws {
        try await runQueued {
            guard let first = try await self.stores.activityStore.activity(id: firstID),
                  let second = try await self.stores.activityStore.activity(id: secondID) else { return }
            try await self.stores.activityStore.dismissOverlap(DismissedOverlap(first, second))
            self.dismissedOverlaps = try await self.stores.activityStore.dismissedOverlaps()
        }
    }
}
