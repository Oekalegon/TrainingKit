import Foundation

/// A course made of a recorded track (IOS-164, KIT-42).
extension Course {
    /// The course of `routes`, an activity's own route or, for a joined activity, its parts' routes; `nil` when they
    /// have fewer than two points with a valid coordinate. It is stored as a recorded line (``CourseSource/gpx``).
    ///
    /// - Parameters:
    ///   - name: The course's name.
    ///   - routes: The routes, in any order.
    ///   - elevation: The activity's heights over time. Where they reach they are the course's heights, as the
    ///     activity's charts show them; elsewhere a point keeps its own height, or none.
    ///   - now: When it is made.
    public static func recorded(
        named name: String, routes: [ActivityRoute], elevation: [ElevationSample]?, now: Date
    ) -> Course? {
        let samples = (elevation ?? []).sorted { $0.time < $1.time }
        let points = routes.flatMap(\.points)
            .filter(\.hasValidCoordinate)
            .sorted { $0.timestamp < $1.timestamp }
            .map { point in
                CoursePoint(
                    latitude: point.latitude, longitude: point.longitude,
                    altitude: height(at: point.timestamp, in: samples) ?? point.altitude)
            }
        guard points.count >= 2 else { return nil }
        return Course(name: name, points: points, source: .gpx, modifiedAt: now)
    }

    /// The height at `time`, between the two samples round it; `nil` outside the samples.
    private static func height(at time: Date, in samples: [ElevationSample]) -> Double? {
        guard let first = samples.first, let last = samples.last, time >= first.time, time <= last.time else { return nil }
        var low = 0, high = samples.count - 1
        while low < high {
            let middle = (low + high) / 2
            if samples[middle].time < time { low = middle + 1 } else { high = middle }
        }
        let after = samples[low]
        guard low > 0, after.time > time else { return after.meters }
        let before = samples[low - 1]
        let fraction = time.timeIntervalSince(before.time) / after.time.timeIntervalSince(before.time)
        return before.meters + (after.meters - before.meters) * fraction
    }
}
