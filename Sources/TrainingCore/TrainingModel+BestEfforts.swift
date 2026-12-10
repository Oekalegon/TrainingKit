import Foundation

/// Best efforts of activities stored before they were worked out (IOS-139).
extension TrainingModel {
    /// Works out ``Activity/bestEfforts`` for every stored activity that lacks them, and reloads
    /// ``activities`` if any did. Call it once the app has launched; later calls find nothing to do
    /// beyond what another device on an older version synced in.
    ///
    /// Best efforts don't feed the training load, so nothing is recomputed. Serialized with imports
    /// through the same queue.
    ///
    /// - Returns: How many activities were updated.
    /// - Throws: Whatever the activity store throws.
    @discardableResult
    public func backfillBestEfforts() async throws -> Int {
        var count = 0
        try await runQueued {
            count = try await self.stores.activityStore.backfillBestEfforts()
            if count > 0, let range = self.loadedRange {
                self.activities = try await self.stores.activityStore.activities(in: range)
            }
        }
        return count
    }
}
