import Foundation

extension TrainingModel {
    /// Writes the threshold powers the athlete's recent activities call for (IOS-187): for each sport with power zones
    /// and each kind of power source, ``AthleteProfile/updatingEstimatedPowerThreshold(activities:sport:source:asOf:estimator:)``.
    ///
    /// Reads the stored activities of the windows the estimates look back over, not only the loaded range, without their
    /// samples (``ActivityStore/powerEffortActivities(in:)``). A failed
    /// read changes nothing. The profile is saved and zones recomputed through ``updateAthlete(asOf:_:)``.
    ///
    /// - Parameter today: The day to estimate for.
    /// - Returns: Whether any threshold was written.
    /// - Throws: Whatever the activity read or the profile save throws.
    @discardableResult
    public func updateEstimatedPowerThresholds(asOf today: Date = .now) async throws -> Bool {
        let days = Double(PowerThresholdEstimator.criticalPowerWindowDays + PowerThresholdEstimator.seriesIntervalDays)
        let from = today.addingTimeInterval(-days * 86_400)
        let stored = try await stores.activityStore.powerEffortActivities(in: from...today)
        guard !stored.isEmpty else { return false }
        return try await updateAthlete(asOf: today) { athlete in
            var result = athlete
            for sport in [Sport.running, .cycling] {
                for source in PowerSource.allCases {
                    result = result.updatingEstimatedPowerThreshold(
                        activities: stored, sport: sport, source: source, asOf: today)
                }
            }
            return result
        }
    }
}
