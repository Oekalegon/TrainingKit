import Foundation

/// One recorded location along an ``ActivityRoute``.
///
/// Mirrors what a GPS fix carries (HealthKit hands them over as `CLLocation`s), without depending
/// on CoreLocation, so routes stay plain values `TrainingCore` can encode, compare and send.
public struct RoutePoint: Sendable, Codable, Hashable {
    /// The latitude, in degrees (positive north of the equator).
    public var latitude: Double
    /// The longitude, in degrees (positive east of Greenwich).
    public var longitude: Double
    /// The altitude above sea level, in meters, or `nil` when the fix had no valid altitude (a
    /// location whose vertical accuracy was unknown).
    public var altitude: Double?
    /// When the location was recorded.
    public var timestamp: Date
    /// The radius of uncertainty of ``latitude`` and ``longitude``, in meters, when the source
    /// reported one.
    public var horizontalAccuracy: Double?

    /// Creates a route point.
    ///
    /// - Parameters:
    ///   - latitude: The latitude, in degrees.
    ///   - longitude: The longitude, in degrees.
    ///   - altitude: The altitude above sea level, in meters, if known.
    ///   - timestamp: When the location was recorded.
    ///   - horizontalAccuracy: The horizontal uncertainty, in meters, if known.
    public init(latitude: Double, longitude: Double, altitude: Double?, timestamp: Date, horizontalAccuracy: Double? = nil) {
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
        self.timestamp = timestamp
        self.horizontalAccuracy = horizontalAccuracy
    }

    /// Whether ``latitude`` and ``longitude`` are finite and on the globe (latitude within ±90°,
    /// longitude within ±180°). ``GeographicBounds/init(enclosing:)`` skips points that aren't.
    public var hasValidCoordinate: Bool {
        latitude.isFinite && longitude.isFinite && (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }
}
