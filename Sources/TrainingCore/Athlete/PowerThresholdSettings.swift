import Foundation

/// A threshold power and the date it takes effect, one entry of ``AthleteProfile/powerThresholdHistory`` (IOS-180).
///
/// The threshold is the highest power that can be held for a long time (about 30 to 60 minutes): FTP for
/// cycling, critical power for running. It belongs to one ``sport`` and one ``powerSource``, since power from
/// different devices isn't on one scale. Kept dated, like ``HeartRateZoneSettings``, so a change is a record of
/// when it changed, and an old activity keeps the zones in effect on its date.
public struct PowerThresholdSettings: Sendable, Codable, Hashable {
    /// The first day this threshold applies, until superseded by a later entry of the same sport and source.
    public var effectiveDate: Date
    /// The sport the threshold is for: running or cycling (see ``PowerZoneScheme/scheme(for:)``).
    public var sport: Sport
    /// The kind of device whose power the threshold is on the scale of.
    public var powerSource: PowerSource
    /// The threshold power, in watts. Positive and finite.
    public var thresholdWatts: Double
    /// Where ``thresholdWatts`` came from.
    public var source: ThresholdPowerSource

    /// Creates a dated threshold power.
    ///
    /// - Parameters:
    ///   - effectiveDate: The first day the threshold applies.
    ///   - sport: The sport it is for.
    ///   - powerSource: The kind of device whose power it is measured on.
    ///   - thresholdWatts: The threshold power, in watts.
    ///   - source: Where the value came from; defaults to `.manual`.
    public init(
        effectiveDate: Date, sport: Sport, powerSource: PowerSource, thresholdWatts: Double,
        source: ThresholdPowerSource = .manual
    ) {
        self.effectiveDate = effectiveDate
        self.sport = sport
        self.powerSource = powerSource
        self.thresholdWatts = thresholdWatts
        self.source = source
    }
}
