import Foundation

extension TrainingModel {
    /// The weekly best stretch of `distance` over the last `weeks` weeks (IOS-189): the points of the best-pace graphs,
    /// oldest first; see ``BestEffortProgress``.
    ///
    /// Reads the stored activities back as far as the oldest point's window reaches, without their samples
    /// (``ActivityStore/bestEffortActivities(in:)``).
    ///
    /// - Parameters:
    ///   - distance: The distance, such as 5 km or 10 km.
    ///   - sport: The sport; running by default.
    ///   - weeks: How many weekly points, at most 156.
    ///   - today: The day of the last point.
    /// - Throws: Whatever the activity read throws.
    public func bestEffortProgress(
        distance: BestEffortDistance, sport: Sport = .running, weeks: Int, asOf today: Date = .now
    ) async throws -> [BestEffortProgressPoint] {
        let count = min(max(weeks, 1), 156)
        let days = Double((count - 1) * BestEffortProgress.intervalDays + BestEffortProgress.windowDays)
        let stored = try await stores.activityStore.bestEffortActivities(in: today.addingTimeInterval(-days * 86_400)...today)
        return BestEffortProgress.series(activities: stored, distance: distance, sport: sport, through: today, weeks: count)
    }
}
