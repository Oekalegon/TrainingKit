import Foundation

/// The fastest stretch of one distance the athlete ran in the weeks up to a day (IOS-189).
public struct BestEffortProgressPoint: Sendable, Hashable, Identifiable {
    /// The day the window ends on.
    public let date: Date
    /// The distance, in metres.
    public let distanceMeters: Double
    /// How long the fastest stretch of that distance took in the window, in seconds of elapsed time.
    public let seconds: TimeInterval
    /// The activity the stretch was in.
    public let activityID: UUID

    public var id: Date { date }

    /// The pace over the stretch, in seconds per kilometre.
    public var secondsPerKilometer: Double { seconds / (distanceMeters / 1_000) }
}

/// How the athlete's best 5 km, 10 km or other distance has moved: a point a week, each the fastest stretch of that
/// distance inside any run in the ``windowDays`` days up to it (IOS-189).
///
/// This reads the ``BestEffort``s each run already has, so it needs no samples. It is a plain measure of speed over a
/// distance: unlike the power and heart-rate lines it doesn't depend on the watch's power, the body mass, the heart
/// rate or (much) the weather, which is why it is the one to read when those disagree. It is also only a best stretch
/// inside any run, not a race: a fast finish counts, an easy week leaves the line where the last hard one put it, and
/// the time includes any pause inside the stretch.
public enum BestEffortProgress {
    /// How far back each point looks, in days: 6 weeks.
    public static let windowDays = 42
    /// The days between points.
    public static let intervalDays = 7

    /// The points over the last `weeks` weeks, oldest first; a week with no effort of `distance` in its window has no
    /// point.
    ///
    /// - Parameters:
    ///   - activities: Every activity; those of another sport or without best efforts are left out.
    ///   - distance: The distance to read.
    ///   - sport: The sport; running by default.
    ///   - date: The day of the last point.
    ///   - weeks: How many weekly points, the last one on `date`.
    public static func series(
        activities: [Activity], distance: BestEffortDistance, sport: Sport = .running, through date: Date, weeks: Int
    ) -> [BestEffortProgressPoint] {
        let efforts: [(start: Date, seconds: TimeInterval, id: UUID)] = activities.compactMap { activity in
            guard activity.sport == sport,
                let best = activity.bestEfforts?.filter({ $0.distanceMeters == distance.meters && $0.duration > 0 })
                    .min(by: { $0.duration < $1.duration })
            else { return nil }
            return (activity.start, best.duration, activity.id)
        }
        return (0..<max(weeks, 1)).reversed().compactMap { back in
            let day = date.addingTimeInterval(-Double(back * intervalDays) * 86_400)
            let from = day.addingTimeInterval(-Double(windowDays) * 86_400)
            guard let best = efforts.filter({ $0.start > from && $0.start <= day }).min(by: { $0.seconds < $1.seconds })
            else { return nil }
            return BestEffortProgressPoint(date: day, distanceMeters: distance.meters, seconds: best.seconds, activityID: best.id)
        }
    }
}
