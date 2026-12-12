import Foundation

/// One point of a ``Course``: where it is and, when known, how high.
///
/// Unlike a ``RoutePoint`` it has no time: a course is a line to run, not a record of a run.
public struct CoursePoint: Sendable, Codable, Hashable {
    /// Latitude in degrees, -90 to 90.
    public var latitude: Double
    /// Longitude in degrees, -180 to 180.
    public var longitude: Double
    /// Height above sea level in meters, or `nil` when the source had none (a GPX file without `<ele>`, a course drawn
    /// on the map before heights are looked up).
    public var altitude: Double?

    /// Creates a point.
    ///
    /// - Parameters:
    ///   - latitude: Latitude in degrees.
    ///   - longitude: Longitude in degrees.
    ///   - altitude: Height above sea level in meters, if known.
    public init(latitude: Double, longitude: Double, altitude: Double? = nil) {
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
    }

    /// Whether the coordinate is finite and on the globe.
    public var hasValidCoordinate: Bool {
        latitude.isFinite && longitude.isFinite && (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }

    /// The great-circle distance to `other` in meters (haversine, on a sphere of the Earth's mean radius).
    ///
    /// - Parameter other: The other point.
    public func distance(to other: CoursePoint) -> Double {
        let radians = Double.pi / 180
        let dLatitude = (other.latitude - latitude) * radians
        let dLongitude = (other.longitude - longitude) * radians
        let a = sin(dLatitude / 2) * sin(dLatitude / 2)
            + cos(latitude * radians) * cos(other.latitude * radians) * sin(dLongitude / 2) * sin(dLongitude / 2)
        return 2 * Self.earthRadius * atan2(a.squareRoot(), (1 - a).squareRoot())
    }

    /// The Earth's mean radius in meters.
    static let earthRadius = 6_371_008.8
}

/// Where a ``Course`` came from.
public enum CourseSource: String, Sendable, Codable, Hashable, CaseIterable {
    /// Read from a GPX file.
    case gpx
    /// Drawn on the map.
    case drawn
}

/// A route for a run still to come (IOS-156): a GPX file the athlete has, or a line drawn on the map, that planned
/// workouts and races can point to (``PlannedActivity/courseID``, ``Race/courseID``). One course can serve several of
/// them.
///
/// Courses are where the athlete is going to be, so they stay on the device, like routes: they are stored in a
/// ``CourseStore`` that doesn't sync through iCloud, and go between the athlete's devices another way. ``modifiedAt``
/// lets two copies of a course be told apart: the later one wins.
public struct Course: Identifiable, Sendable, Codable, Hashable {
    /// The course's identity, which planned workouts and races refer to.
    public let id: UUID
    /// The name shown in lists, never empty once saved through the ``TrainingModel``.
    public var name: String
    /// The line, in running order.
    public var points: [CoursePoint]
    /// Where the course came from.
    public var source: CourseSource
    /// When the course was last changed.
    public var modifiedAt: Date

    /// Creates a course.
    ///
    /// - Parameters:
    ///   - id: The identity; a new one by default.
    ///   - name: The name.
    ///   - points: The line, in running order.
    ///   - source: Where it came from.
    ///   - modifiedAt: When it was last changed; now by default.
    public init(id: UUID = UUID(), name: String, points: [CoursePoint], source: CourseSource, modifiedAt: Date = .now) {
        self.id = id
        self.name = name
        self.points = points
        self.source = source
        self.modifiedAt = modifiedAt
    }

    /// The length of the line in meters, over the points with a valid coordinate.
    public var distanceMeters: Double {
        let valid = points.filter(\.hasValidCoordinate)
        return zip(valid, valid.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) }
    }

    /// Whether every point with a valid coordinate has a height, so that an elevation profile can be drawn. A course
    /// without points has none.
    public var hasElevation: Bool {
        let valid = points.filter(\.hasValidCoordinate)
        return !valid.isEmpty && valid.allSatisfy { $0.altitude?.isFinite == true }
    }

    /// The box enclosing every point with a valid coordinate, or `nil` when there is none.
    public var geographicBounds: GeographicBounds? {
        var bounds: GeographicBounds?
        for point in points where point.hasValidCoordinate {
            if var current = bounds {
                current.minLatitude = min(current.minLatitude, point.latitude)
                current.maxLatitude = max(current.maxLatitude, point.latitude)
                current.minLongitude = min(current.minLongitude, point.longitude)
                current.maxLongitude = max(current.maxLongitude, point.longitude)
                bounds = current
            } else {
                bounds = GeographicBounds(
                    minLatitude: point.latitude, maxLatitude: point.latitude,
                    minLongitude: point.longitude, maxLongitude: point.longitude
                )
            }
        }
        return bounds
    }

    /// What lists show of the course, without its points.
    public var summary: CourseSummary {
        CourseSummary(
            id: id, name: name, source: source, modifiedAt: modifiedAt, distanceMeters: distanceMeters,
            pointCount: points.count
        )
    }
}

/// A ``Course`` without its points: what a list of courses shows, read without decoding every line.
public struct CourseSummary: Identifiable, Sendable, Codable, Hashable {
    /// The course's ``Course/id``.
    public let id: UUID
    /// The course's ``Course/name``.
    public var name: String
    /// The course's ``Course/source``.
    public var source: CourseSource
    /// The course's ``Course/modifiedAt``.
    public var modifiedAt: Date
    /// The course's ``Course/distanceMeters``.
    public var distanceMeters: Double
    /// How many points the course has.
    public var pointCount: Int

    /// Creates a summary.
    ///
    /// - Parameters:
    ///   - id: The course's id.
    ///   - name: Its name.
    ///   - source: Where it came from.
    ///   - modifiedAt: When it was last changed.
    ///   - distanceMeters: Its length in meters.
    ///   - pointCount: How many points it has.
    public init(id: UUID, name: String, source: CourseSource, modifiedAt: Date, distanceMeters: Double, pointCount: Int) {
        self.id = id
        self.name = name
        self.source = source
        self.modifiedAt = modifiedAt
        self.distanceMeters = distanceMeters
        self.pointCount = pointCount
    }
}

/// A deleted ``Course``, remembered so that the delete can reach the athlete's other device instead of the course
/// coming back from it.
public struct CourseDeletion: Sendable, Codable, Hashable {
    /// The deleted course's id.
    public var id: UUID
    /// When it was deleted.
    public var deletedAt: Date

    /// Creates a deletion.
    ///
    /// - Parameters:
    ///   - id: The deleted course's id.
    ///   - deletedAt: When it was deleted.
    public init(id: UUID, deletedAt: Date) {
        self.id = id
        self.deletedAt = deletedAt
    }
}
