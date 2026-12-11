import Foundation

/// The altitude at a point in time during an ``Activity``.
///
/// Derived from the altitude of the workout's route (``RoutePoint/altitude``), averaged over
/// ``windowSeconds``-long windows. It carries only a time, so a map finds the matching position by
/// looking that time up in the ``ActivityRoute``.
public struct ElevationSample: Sendable, Codable, Hashable {
    /// How long a window the stored altitude is averaged over.
    public static let windowSeconds: TimeInterval = 5

    /// The mean time of the readings in the window.
    public let time: Date
    /// Altitude above sea level, in meters.
    public let meters: Double

    /// Creates an elevation sample.
    ///
    /// - Parameters:
    ///   - time: When this altitude was recorded.
    ///   - meters: Altitude above sea level, in meters.
    public init(time: Date, meters: Double) {
        self.time = time
        self.meters = meters
    }

    /// The elevation series of a route: the altitudes of its points, averaged over windows.
    ///
    /// - Parameter points: The route's points, in any order; those without a finite altitude are skipped.
    /// - Returns: One sample per window that has an altitude, in time order; empty when none has one.
    public static func samples(from points: [RoutePoint]) -> [ElevationSample] {
        let readings = points.compactMap { point -> (time: Date, value: Double)? in
            guard let altitude = point.altitude, altitude.isFinite else { return nil }
            return (point.timestamp, altitude)
        }
        return WindowAverage.average(readings, everySeconds: windowSeconds)
            .map { ElevationSample(time: $0.time, meters: $0.value) }
    }
}
