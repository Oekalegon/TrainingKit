import Foundation

/// How far an activity's heart rate drifted up against its power, from the first half to the second (IOS-188).
///
/// The efficiency of a half is its mean power divided by its mean heart rate, in watts per beat a minute. The
/// decoupling is how much of the first half's efficiency was lost by the second, so a positive figure means the heart
/// rate rose against the power. Under about 5 % on a long easy run is the usual sign that the aerobic base is good for
/// that duration.
public struct PowerDecoupling: Sendable, Codable, Hashable {
    /// The first half's mean power over its mean heart rate.
    public let firstHalfEfficiency: Double
    /// The second half's mean power over its mean heart rate.
    public let secondHalfEfficiency: Double
    /// The efficiency lost from the first half to the second, as a percentage of the first (negative when it rose).
    public var percent: Double { (firstHalfEfficiency - secondHalfEfficiency) / firstHalfEfficiency * 100 }

    /// Creates a decoupling.
    public init(firstHalfEfficiency: Double, secondHalfEfficiency: Double) {
        self.firstHalfEfficiency = firstHalfEfficiency
        self.secondHalfEfficiency = secondHalfEfficiency
    }
}

/// Works out an activity's ``PowerDecoupling`` (IOS-188).
///
/// It looks at the part after the first ``warmUpSeconds`` (while the heart rate is still rising to the effort) and cuts
/// that in two halves by time. It needs a long enough run and power with a heart rate in both halves. A pause has no
/// readings, so it adds nothing to either half. Like the steady stretches (``PowerEffortCalculator``) it is only meaningful on a steady run;
/// the caller decides which runs to show it for.
public struct PowerDecouplingCalculator: Sendable {
    /// The shortest activity, in seconds, that gets a decoupling: an hour.
    public static let minimumDuration: TimeInterval = 3_600
    /// The start of the run that is left out, in seconds.
    public static let warmUpSeconds: TimeInterval = 600
    /// The fewest power readings, with a heart rate, each half needs.
    public static let minimumReadings = 60

    /// Creates a calculator.
    public init() {}

    /// The decoupling of `activity`, or `nil` when it is too short, has no power or heart rate, or a half has too few
    /// readings to say.
    public func decoupling(of activity: Activity) -> PowerDecoupling? {
        guard activity.duration >= Self.minimumDuration,
            let power = activity.powerSamples?.filter({ $0.watts.isFinite && $0.watts >= 0 && $0.time >= activity.start }),
            !power.isEmpty, !activity.heartRate.isEmpty
        else { return nil }
        let heartRate = activity.heartRate
            .filter { $0.bpm.isFinite && $0.bpm > 0 }
            .map { (offset: $0.time.timeIntervalSince(activity.start), bpm: $0.bpm) }
            .sorted { $0.offset < $1.offset }
        guard !heartRate.isEmpty else { return nil }

        // Each power reading with the heart rate nearest in time, within the power window.
        var pairs: [(offset: TimeInterval, watts: Double, bpm: Double)] = []
        var nearest = 0
        for sample in power.sorted(by: { $0.time < $1.time }) {
            let offset = sample.time.timeIntervalSince(activity.start)
            guard offset >= Self.warmUpSeconds else { continue }
            while nearest + 1 < heartRate.count,
                abs(heartRate[nearest + 1].offset - offset) <= abs(heartRate[nearest].offset - offset)
            {
                nearest += 1
            }
            guard abs(heartRate[nearest].offset - offset) <= PowerSample.windowSeconds else { continue }
            pairs.append((offset, sample.watts, heartRate[nearest].bpm))
        }
        guard let first = pairs.first, let last = pairs.last, last.offset > first.offset else { return nil }
        let middle = (first.offset + last.offset) / 2
        let firstHalf = pairs.filter { $0.offset < middle }
        let secondHalf = pairs.filter { $0.offset >= middle }
        guard firstHalf.count >= Self.minimumReadings, secondHalf.count >= Self.minimumReadings,
            let one = Self.efficiency(firstHalf), let two = Self.efficiency(secondHalf)
        else { return nil }
        return PowerDecoupling(firstHalfEfficiency: one, secondHalfEfficiency: two)
    }

    private static func efficiency(_ pairs: [(offset: TimeInterval, watts: Double, bpm: Double)]) -> Double? {
        let watts = pairs.reduce(0) { $0 + $1.watts } / Double(pairs.count)
        let bpm = pairs.reduce(0) { $0 + $1.bpm } / Double(pairs.count)
        return watts > 0 && bpm > 0 ? watts / bpm : nil
    }
}
