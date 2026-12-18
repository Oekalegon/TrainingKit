import Foundation

/// Where a ``PowerThresholdSettings/thresholdWatts`` value came from (IOS-180): typed in by the athlete, a test, or
/// an estimate worked out from the athlete's runs (IOS-186, IOS-187).
///
/// Like ``LactateThresholdSource`` it lets a host app show how far the number can be trusted and keeps an
/// automatic update from replacing a better value (see ``isReplaceable(by:asOf:)``).
public enum ThresholdPowerSource: Sendable, Codable, Hashable {
    /// Worked out by the app from the athlete's activities. The least reliable, so any other source replaces it.
    case estimate
    /// Typed in by the athlete without saying how it was found.
    case manual
    /// Measured by a test (a 20-minute test or a critical-power test) on `measuredOn`.
    ///
    /// - Parameter measuredOn: The day the test was done, so it can age (see ``testFreshness``).
    case test(measuredOn: Date)

    /// How long a ``test(measuredOn:)`` keeps its top rank: 90 days, the window Stryd and intervals.icu use
    /// for their power-duration curve.
    public static let testFreshness: TimeInterval = 90 * 24 * 60 * 60

    /// How far this source can be trusted on `today`, higher being more reliable: ``estimate`` 0, ``manual`` 1,
    /// a fresh ``test(measuredOn:)`` 2. A test older than ``testFreshness`` ranks 1, with a typed-in figure.
    ///
    /// - Parameter today: The day to judge the age of a test on.
    public func reliabilityRank(asOf today: Date) -> Int {
        switch self {
        case .estimate: 0
        case .manual: 1
        case .test(let measuredOn): today.timeIntervalSince(measuredOn) > Self.testFreshness ? 1 : 2
        }
    }

    /// Whether a value from `other`, measured on `today`, may take this source's place without the athlete
    /// deciding: `other` is at least as reliable. A guard for the automatic update (IOS-187).
    ///
    /// - Parameters:
    ///   - other: The source of the value that would replace this one.
    ///   - today: The day of the new value, which is also when this source's age is judged.
    public func isReplaceable(by other: ThresholdPowerSource, asOf today: Date) -> Bool {
        other.reliabilityRank(asOf: today) >= reliabilityRank(asOf: today)
    }
}
