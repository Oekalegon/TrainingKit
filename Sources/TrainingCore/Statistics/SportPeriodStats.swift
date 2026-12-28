import Foundation

/// One sport's contribution to a ``PeriodStats``/``WeeklyStats`` total.
public struct SportPeriodStats: Sendable, Hashable {
    /// The sport these totals cover.
    public let sport: Sport
    /// Total distance covered in this sport during the period.
    public let distanceMeters: Double
    /// Total time spent in this sport during the period.
    public let time: TimeInterval
    /// Total training load from this sport during the period.
    public let load: Double
    /// Seconds spent in each heart-rate zone across this sport's activities.
    public let timeInZone: TimeInZone
    /// How many activities (actual or, for a projected period, planned) contributed.
    public let activityCount: Int
    /// The furthest single activity's distance in this sport, or `nil` if none reported one.
    public let longestActivityDistanceMeters: Double?

    /// Creates a per-sport period statistic.
    ///
    /// - Parameters:
    ///   - sport: The sport these totals cover.
    ///   - distanceMeters: Total distance covered in this sport during the period.
    ///   - time: Total time spent in this sport during the period.
    ///   - load: Total training load from this sport during the period.
    ///   - timeInZone: Seconds spent in each heart-rate zone across this sport's activities.
    ///   - activityCount: How many activities (actual or, for a projected period, planned)
    ///     contributed.
    ///   - longestActivityDistanceMeters: The furthest single activity's distance in this sport,
    ///     or `nil` if none reported one.
    public init(
        sport: Sport,
        distanceMeters: Double,
        time: TimeInterval,
        load: Double,
        timeInZone: TimeInZone,
        activityCount: Int,
        longestActivityDistanceMeters: Double? = nil
    ) {
        self.sport = sport
        self.distanceMeters = distanceMeters
        self.time = time
        self.load = load
        self.timeInZone = timeInZone
        self.activityCount = activityCount
        self.longestActivityDistanceMeters = longestActivityDistanceMeters
    }
}

/// A ``SportPeriodStats`` scoped to a calendar week; kept as a distinct name for readability at
/// ``WeeklyStats/bySport``, since the shape doesn't depend on period length.
public typealias SportWeekStats = SportPeriodStats
