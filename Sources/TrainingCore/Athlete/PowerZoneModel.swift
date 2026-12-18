import Foundation

/// The zone set a sport's power zones follow (IOS-180): Stryd's five zones for running and Coggan's seven for cycling,
/// each a band of fractions of the threshold power.
public enum PowerZoneScheme: Sendable, Hashable {
    /// Stryd's five running zones: easy, moderate, threshold, interval and repetition.
    case running
    /// Coggan's seven cycling zones, from active recovery to neuromuscular.
    case cycling

    /// The scheme for `sport`, or `nil` for a sport that has no power zones.
    ///
    /// - Parameter sport: The sport.
    public static func scheme(for sport: Sport) -> PowerZoneScheme? {
        switch sport {
        case .running: .running
        case .cycling: .cycling
        default: nil
        }
    }

    /// The zones' names and the fraction of threshold power each starts at, lowest first. The last zone is open
    /// above and the first starts at zero.
    ///
    /// Where the published sets leave a gap between two zones (Stryd's 65 % to 80 % starts easy, and Coggan's
    /// 55 to 56 %), each zone runs up to the start of the next, so every power falls in exactly one zone.
    fileprivate var definitions: [(name: String, start: Double)] {
        switch self {
        case .running:
            [("Easy", 0), ("Moderate", 0.80), ("Threshold", 0.90), ("Interval", 1.00), ("Repetition", 1.15)]
        case .cycling:
            [
                ("Active Recovery", 0), ("Endurance", 0.55), ("Tempo", 0.75), ("Threshold", 0.90),
                ("VO₂max", 1.05), ("Anaerobic", 1.20), ("Neuromuscular", 1.50),
            ]
        }
    }
}

/// One power zone: its number, name and watt range.
public struct PowerZone: Sendable, Hashable, Identifiable {
    /// The zone's number, from 1.
    public let number: Int
    /// The zone's name, e.g. "Threshold".
    public let name: String
    /// The lowest power in the zone, in watts, inclusive.
    public let lowerWatts: Double
    /// The power the zone ends below, in watts, or `nil` for the top zone.
    public let upperWatts: Double?

    public var id: Int { number }
}

/// The power zones for one threshold power (IOS-180): the watt boundaries of each zone and which zone a power or a
/// stretch of power falls in.
public struct PowerZoneModel: Sendable, Hashable {
    /// The threshold power the zones are fractions of, in watts.
    public let thresholdWatts: Double
    /// The zone set used.
    public let scheme: PowerZoneScheme
    /// The zones, lowest first.
    public let zones: [PowerZone]

    /// Creates the zones for a threshold, or `nil` when it isn't a positive, finite number of watts.
    ///
    /// - Parameters:
    ///   - thresholdWatts: The threshold power in watts.
    ///   - scheme: The zone set.
    public init?(thresholdWatts: Double, scheme: PowerZoneScheme) {
        guard thresholdWatts.isFinite, thresholdWatts > 0 else { return nil }
        self.thresholdWatts = thresholdWatts
        self.scheme = scheme
        let definitions = scheme.definitions
        zones = definitions.enumerated().map { index, definition in
            PowerZone(
                number: index + 1, name: definition.name, lowerWatts: definition.start * thresholdWatts,
                upperWatts: index + 1 < definitions.count ? definitions[index + 1].start * thresholdWatts : nil)
        }
    }

    /// The zone `watts` falls in, or `nil` for a negative or non-finite power. Zero (coasting) is in zone 1.
    ///
    /// - Parameter watts: The power in watts.
    public func zone(forWatts watts: Double) -> PowerZone? {
        guard watts.isFinite, watts >= 0 else { return nil }
        return zones.last { watts >= $0.lowerWatts }
    }

    /// The seconds spent in each zone by a power series, by zone number. Each sample counts for its window
    /// (``PowerSample/windowSeconds``); samples that aren't valid powers are left out.
    ///
    /// - Parameter samples: The power samples.
    /// - Returns: One entry per zone, in zone order, including zones with no time.
    public func secondsInZones(of samples: [PowerSample]) -> [Double] {
        var seconds = [Double](repeating: 0, count: zones.count)
        for sample in samples {
            if let zone = zone(forWatts: sample.watts) { seconds[zone.number - 1] += PowerSample.windowSeconds }
        }
        return seconds
    }
}
