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

extension HeartRateZoneModel {
    /// The zone (0...5) a heart rate falls in; 0 means below zone 1 (IOS-122).
    ///
    /// The same bucketing as an activity's ``TimeInZone``, so a chart colored with it agrees with the
    /// time-in-zone breakdown: a heart rate on a boundary belongs to the zone above it, and anything
    /// at or above the top of zone 5 is zone 5. Pass the result to ``HeartRateZone/init(rawValue:)``
    /// for a named zone; zone 0 has none.
    ///
    /// - Parameter bpm: The heart rate, in beats per minute.
    /// - Returns: The zone number, or `nil` when this model can't resolve every zone boundary
    ///   (`.lactateThreshold` with no lactate threshold heart rate).
    public func zone(forBPM bpm: Double) -> Int? {
        guard let boundaries = TimeInZoneBuilder.zoneBoundaries(self) else { return nil }
        return TimeInZoneBuilder.zone(for: deltaHRRatio(for: bpm), boundaries: boundaries)
    }
}
