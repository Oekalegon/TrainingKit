import Foundation

extension AthleteProfile {
    /// The ``PowerThresholdSettings`` in effect on `date` for `sport` and `powerSource` (IOS-180): the latest entry
    /// of that sport and source whose effective date is on or before it, or the earliest such entry when `date`
    /// predates them all, like ``heartRateZoneSettings(asOf:)``. `nil` when none was recorded.
    ///
    /// - Parameters:
    ///   - sport: The sport.
    ///   - powerSource: The kind of device the power is from.
    ///   - date: The date to look up, usually an activity's start.
    public func powerThreshold(for sport: Sport, source powerSource: PowerSource, asOf date: Date)
        -> PowerThresholdSettings?
    {
        let entries = powerThresholdHistory
            .filter { $0.sport == sport && $0.powerSource == powerSource }
            .sorted { $0.effectiveDate < $1.effectiveDate }
        return entries.last { $0.effectiveDate <= date } ?? entries.first
    }

    /// The power zones in effect on `date` for `sport` and `powerSource`, or `nil` when the sport has no power
    /// zones or no threshold was recorded for it.
    ///
    /// - Parameters:
    ///   - sport: The sport.
    ///   - powerSource: The kind of device the power is from; defaults to ``PowerSource/unrecordedDefault``.
    ///   - date: The date to look up.
    public func powerZoneModel(
        for sport: Sport, source powerSource: PowerSource = .unrecordedDefault, asOf date: Date
    ) -> PowerZoneModel? {
        guard let scheme = PowerZoneScheme.scheme(for: sport),
            let settings = powerThreshold(for: sport, source: powerSource, asOf: date)
        else { return nil }
        return PowerZoneModel(thresholdWatts: settings.thresholdWatts, scheme: scheme)
    }

    /// The profile with a threshold power recorded from `date` (IOS-180). An entry of the same sport, source and
    /// effective day is replaced; others stay.
    ///
    /// - Parameters:
    ///   - settings: The threshold to record. One that isn't a positive, finite number of watts is ignored.
    public func recordingPowerThreshold(_ settings: PowerThresholdSettings) -> AthleteProfile {
        guard settings.thresholdWatts.isFinite, settings.thresholdWatts > 0 else { return self }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var copy = self
        copy.powerThresholdHistory.removeAll {
            $0.sport == settings.sport && $0.powerSource == settings.powerSource
                && calendar.isDate($0.effectiveDate, inSameDayAs: settings.effectiveDate)
        }
        copy.powerThresholdHistory.append(settings)
        return copy
    }
}
