import Foundation

/// The athlete's body mass on one day, read from Apple Health (IOS-188), for watts per kilogram.
///
/// Kept with the athlete's other health data in the local-only profile record, not synced through CloudKit.
public struct BodyMassReading: Sendable, Codable, Hashable {
    /// When the mass was recorded.
    public let date: Date
    /// The body mass in kilograms. Positive and finite.
    public let kilograms: Double

    /// Creates a reading.
    public init(date: Date, kilograms: Double) {
        self.date = date
        self.kilograms = kilograms
    }
}

extension AthleteProfile {
    /// The shortest and the greatest body mass, in kilograms, that count: outside them a reading is a slip.
    public static let plausibleBodyMass: ClosedRange<Double> = 20...300

    /// The body mass on `date`, in kilograms (IOS-188): the latest reading on or before it, so the watts per kilogram of
    /// an old run doesn't change with today's weight. A date before every reading gets the earliest one. `nil` without
    /// a usable reading.
    ///
    /// - Parameter date: The day to look up.
    public func bodyMassKilograms(asOf date: Date) -> Double? {
        let usable = bodyMassHistory
            .filter { $0.kilograms.isFinite && Self.plausibleBodyMass.contains($0.kilograms) }
            .sorted { $0.date < $1.date }
        return (usable.last { $0.date <= date } ?? usable.first)?.kilograms
    }
}
