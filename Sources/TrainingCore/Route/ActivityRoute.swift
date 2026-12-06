import Foundation

/// The GPS track of one completed ``Activity`` (MAC-108).
///
/// Routes are health information under App Store guideline 5.1.3(ii), like the rest of a completed
/// workout, so they live only in local-only storage (see ``RouteStore``) and travel between the
/// athlete's devices over the direct iPhone-to-Mac link, never through iCloud. ``Activity`` itself
/// only carries the route's ``GeographicBounds``; the points are fetched from the ``RouteStore``
/// when a map needs them.
public struct ActivityRoute: Sendable, Codable, Hashable {
    /// The ``Activity/id`` of the activity this route was recorded during.
    public var activityID: UUID
    /// The recorded locations, oldest first.
    public var points: [RoutePoint]

    /// Creates a route.
    ///
    /// - Parameters:
    ///   - activityID: The ``Activity/id`` of the activity the route belongs to.
    ///   - points: The recorded locations, in any order: they are kept sorted by
    ///     ``RoutePoint/timestamp`` (stably, so points with the same timestamp keep their order).
    public init(activityID: UUID, points: [RoutePoint]) {
        self.activityID = activityID
        self.points = points.enumerated()
            .sorted { $0.element.timestamp == $1.element.timestamp ? $0.offset < $1.offset : $0.element.timestamp < $1.element.timestamp }
            .map(\.element)
    }

    /// The box enclosing every point with a valid coordinate, or `nil` when there is none. See
    /// ``GeographicBounds/init(enclosing:)``.
    public var geographicBounds: GeographicBounds? {
        GeographicBounds(enclosing: points)
    }
}
