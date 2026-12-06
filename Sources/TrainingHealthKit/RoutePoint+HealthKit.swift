import TrainingCore

#if canImport(HealthKit)
import CoreLocation

extension RoutePoint {
    /// Creates a route point from a location of an `HKWorkoutRoute`, or `nil` when the location has
    /// no valid coordinate (a negative `horizontalAccuracy`, CoreLocation's mark for that).
    ///
    /// The altitude is kept only when the location's `verticalAccuracy` says it is valid.
    ///
    /// - Parameter location: One location of a workout route.
    public init?(healthKitLocation location: CLLocation) {
        guard location.horizontalAccuracy >= 0 else { return nil }
        self.init(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            altitude: location.verticalAccuracy >= 0 ? location.altitude : nil,
            timestamp: location.timestamp,
            horizontalAccuracy: location.horizontalAccuracy
        )
    }
}
#endif
