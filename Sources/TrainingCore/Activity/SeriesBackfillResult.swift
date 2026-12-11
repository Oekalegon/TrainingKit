/// What one ``TrainingModel/backfillSeries(using:limit:asOf:)`` pass did.
public struct SeriesBackfillResult: Sendable, Hashable {
    /// How many activities got a series.
    public var updated: Int
    /// How many activities are still to be handled: those beyond the limit, and workouts the reader
    /// left to be asked again.
    public var remaining: Int

    /// Creates a result.
    ///
    /// - Parameters:
    ///   - updated: How many activities got a series.
    ///   - remaining: How many are still to be handled.
    public init(updated: Int = 0, remaining: Int = 0) {
        self.updated = updated
        self.remaining = remaining
    }
}
