extension GeographicBounds {
    /// The smallest box enclosing `points`, or `nil` when none of them has a valid coordinate.
    ///
    /// Points whose coordinate isn't finite or isn't on the globe (see
    /// ``RoutePoint/hasValidCoordinate``) are skipped rather than stretching the box. Longitudes
    /// are compared as plain numbers, as everywhere ``GeographicBounds`` is used (for instance when
    /// two activities are joined), so a route crossing the 180° meridian gets a box spanning the
    /// globe the other way round; no activity the app records is expected to do that.
    ///
    /// - Parameter points: The locations to enclose, in any order.
    public init?(enclosing points: some Sequence<RoutePoint>) {
        var bounds: GeographicBounds?
        for point in points where point.hasValidCoordinate {
            if var current = bounds {
                current.minLatitude = Swift.min(current.minLatitude, point.latitude)
                current.maxLatitude = Swift.max(current.maxLatitude, point.latitude)
                current.minLongitude = Swift.min(current.minLongitude, point.longitude)
                current.maxLongitude = Swift.max(current.maxLongitude, point.longitude)
                bounds = current
            } else {
                bounds = GeographicBounds(
                    minLatitude: point.latitude, maxLatitude: point.latitude,
                    minLongitude: point.longitude, maxLongitude: point.longitude
                )
            }
        }
        guard let bounds else { return nil }
        self = bounds
    }
}
