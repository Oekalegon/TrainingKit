import Foundation

extension HeartRateZoneModel {
    /// The zone (0...5) a heart rate falls in; 0 means below zone 1 (IOS-122).
    ///
    /// The same bucketing as an activity's ``TimeInZone``, so a chart colored with it agrees with the
    /// time-in-zone breakdown: a heart rate on a boundary belongs to the zone above it, and anything
    /// at or above the top of zone 5 is zone 5. Pass the result to ``HeartRateZone/init(rawValue:)``
    /// for a named zone; zone 0 has none.
    ///
    /// A NaN heart rate gives zone 0, so drop non-finite samples before bucketing.
    ///
    /// - Parameter bpm: The heart rate, in beats per minute.
    /// - Returns: The zone number, or `nil` when this model can't resolve every zone boundary
    ///   (`.lactateThreshold` with no lactate threshold heart rate).
    public func zone(forBPM bpm: Double) -> Int? {
        guard let boundaries = TimeInZoneBuilder.zoneBoundaries(self) else { return nil }
        return TimeInZoneBuilder.zone(for: deltaHRRatio(for: bpm), boundaries: boundaries)
    }
}
