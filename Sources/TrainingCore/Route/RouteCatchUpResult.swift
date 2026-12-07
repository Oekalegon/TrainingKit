/// What one ``RouteCatchUp/run(limit:)`` pass did.
public struct RouteCatchUpResult: Sendable, Hashable {
    /// How many routes were read and stored.
    public var routesSaved: Int
    /// How many activities turned out to have no route, and are now remembered as such.
    public var checkedWithoutRoute: Int
    /// How many reads failed; those activities are tried again on the next pass.
    public var failed: Int
    /// How many activities are still to be checked: those beyond the pass's limit, those not
    /// reached because the pass was cancelled (reads it interrupted included), and the failed ones.
    public var remaining: Int

    /// Creates a result.
    ///
    /// - Parameters:
    ///   - routesSaved: How many routes were stored.
    ///   - checkedWithoutRoute: How many activities were found to have no route.
    ///   - failed: How many reads failed.
    ///   - remaining: How many activities are still to be checked.
    public init(routesSaved: Int = 0, checkedWithoutRoute: Int = 0, failed: Int = 0, remaining: Int = 0) {
        self.routesSaved = routesSaved
        self.checkedWithoutRoute = checkedWithoutRoute
        self.failed = failed
        self.remaining = remaining
    }

    /// Whether every activity the reader can serve has now been checked: nothing is left for
    /// another pass.
    public var isComplete: Bool { remaining == 0 }
}
