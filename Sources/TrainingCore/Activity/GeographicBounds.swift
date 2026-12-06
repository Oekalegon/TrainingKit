/// The geographic bounding box an ``Activity`` took place within.
///
/// Not the route itself: the GPS points are an ``ActivityRoute`` in a ``RouteStore`` (MAC-108),
/// kept apart because they're large and only needed for maps, never for any load or fitness math.
/// This box, which ``ActivityRoute/geographicBounds`` computes, is enough to answer "roughly where
/// did this happen" without loading them.
public struct GeographicBounds: Sendable, Codable, Hashable {
    /// The southernmost latitude covered, in degrees.
    public var minLatitude: Double
    /// The northernmost latitude covered, in degrees.
    public var maxLatitude: Double
    /// The westernmost longitude covered, in degrees.
    public var minLongitude: Double
    /// The easternmost longitude covered, in degrees.
    public var maxLongitude: Double

    /// Creates a geographic bounding box.
    ///
    /// - Parameters:
    ///   - minLatitude: The southernmost latitude covered, in degrees.
    ///   - maxLatitude: The northernmost latitude covered, in degrees.
    ///   - minLongitude: The westernmost longitude covered, in degrees.
    ///   - maxLongitude: The easternmost longitude covered, in degrees.
    public init(minLatitude: Double, maxLatitude: Double, minLongitude: Double, maxLongitude: Double) {
        self.minLatitude = minLatitude
        self.maxLatitude = maxLatitude
        self.minLongitude = minLongitude
        self.maxLongitude = maxLongitude
    }
}
