import Foundation

/// One stored activity's id, source and start, without anything else: what
/// ``ActivityStore/activitySources()`` lists (MAC-108), so a pass over years of history (such as
/// ``RouteCatchUp``) can see every activity without decoding its samples.
public struct ActivitySourceEntry: Sendable, Hashable {
    /// The activity's ``Activity/id``.
    public var id: UUID
    /// Where the activity came from (``Activity/source``).
    public var source: ActivitySource
    /// When the activity started (``Activity/start``).
    public var start: Date

    /// Creates an entry.
    ///
    /// - Parameters:
    ///   - id: The activity's id.
    ///   - source: The activity's source.
    ///   - start: The activity's start.
    public init(id: UUID, source: ActivitySource, start: Date) {
        self.id = id
        self.source = source
        self.start = start
    }
}

extension ActivitySourceEntry {
    /// The entry for `activity`.
    ///
    /// - Parameter activity: The activity to describe.
    public init(_ activity: Activity) {
        self.init(id: activity.id, source: activity.source, start: activity.start)
    }
}
