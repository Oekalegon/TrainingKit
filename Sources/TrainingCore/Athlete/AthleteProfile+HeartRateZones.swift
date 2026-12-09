import Foundation

extension AthleteProfile {
    /// The heart-rate zones in effect on `date` (IOS-122), for showing a past activity in the zones it
    /// was done in rather than today's.
    ///
    /// Built from ``heartRateZoneSettings(asOf:)``, so it follows the same rules as training load and
    /// time in zone: the latest ``heartRateZoneHistory`` entry whose effective date is on or before
    /// `date`, or the earliest entry when `date` predates them all. A later change to resting or max
    /// heart rate, lactate threshold or zone method therefore leaves an older activity's zones alone.
    ///
    /// Use ``currentHeartRateZoneSettings`` for today's zones, e.g. for planning.
    ///
    /// - Parameter date: The date to look up, usually an activity's start.
    /// - Returns: The zone model, or `nil` when no heart-rate settings have been recorded.
    public func heartRateZoneModel(asOf date: Date) -> HeartRateZoneModel? {
        heartRateZoneSettings(asOf: date).map(HeartRateZoneModel.init(settings:))
    }
}
