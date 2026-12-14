import Foundation

/// The figures of a power series (IOS-131): average, the highest power held for
/// ``maximumHoldSeconds`` and the normalized power.
public struct PowerStats: Sendable, Hashable {
    /// How long the maximum must be held, so a single spike isn't the maximum.
    public static let maximumHoldSeconds: TimeInterval = 10
    /// The rolling window of the normalized power.
    public static let normalizedWindowSeconds: TimeInterval = 30

    /// The mean power over the time with readings, coasting included, in watts.
    public var averageWatts: Double
    /// The highest mean power over ``maximumHoldSeconds``, in watts; the highest sample when the series
    /// is shorter.
    public var maximumWatts: Double
    /// The normalized power, in watts: the fourth root of the mean fourth power of the 30-second rolling
    /// average, which weighs hard surges as the body feels them. `nil` when the series is shorter than
    /// the window.
    public var normalizedWatts: Double?

    /// Creates the figures.
    ///
    /// - Parameters:
    ///   - averageWatts: The mean power.
    ///   - maximumWatts: The highest power held.
    ///   - normalizedWatts: The normalized power.
    public init(averageWatts: Double, maximumWatts: Double, normalizedWatts: Double?) {
        self.averageWatts = averageWatts
        self.maximumWatts = maximumWatts
        self.normalizedWatts = normalizedWatts
    }

    /// The figures of a power series, or `nil` when it is empty.
    ///
    /// Each sample stands for one ``PowerSample/windowSeconds`` window. A rolling window only counts
    /// where its samples span it, so a window across a pause is left out (``rollingMeans(of:over:)``).
    ///
    /// - Parameter samples: The power samples, in any order.
    public init?(samples: [PowerSample]) {
        let sorted = samples.sorted { $0.time < $1.time }
        guard !sorted.isEmpty else { return nil }
        let average = sorted.reduce(0) { $0 + $1.watts } / Double(sorted.count)
        let held = Self.rollingMeans(of: sorted, over: Self.maximumHoldSeconds)
        let maximum = held.max() ?? sorted.map(\.watts).max() ?? 0
        let rolling = Self.rollingMeans(of: sorted, over: Self.normalizedWindowSeconds)
        let normalized: Double? = rolling.isEmpty
            ? nil : pow(rolling.reduce(0) { $0 + pow($1, 4) } / Double(rolling.count), 0.25)
        self.init(averageWatts: average, maximumWatts: maximum, normalizedWatts: normalized)
    }

    /// A gap between two samples longer than this is a pause: no rolling window reaches across it.
    static let pauseSeconds: TimeInterval = 3 * PowerSample.windowSeconds

    /// The mean of each full window of `seconds` that ends at a sample, in time order.
    ///
    /// Each sample stands for its ``PowerSample/windowSeconds`` window, so a window is full when its samples span
    /// `seconds` (half a window's leeway, as a sample's time is the mean of its readings), and it holds no pause. This
    /// goes by time rather than a count of samples, so readings that came irregularly, or less than every five seconds,
    /// still have their windows.
    static func rollingMeans(of sorted: [PowerSample], over seconds: TimeInterval) -> [Double] {
        let span = max(0, seconds - PowerSample.windowSeconds * 1.5)
        var result: [Double] = []
        var start = 0
        var lastBreak = 0
        var sum = 0.0
        for (index, sample) in sorted.enumerated() {
            if index > 0, sample.time.timeIntervalSince(sorted[index - 1].time) > pauseSeconds { lastBreak = index }
            sum += sample.watts
            while sorted[start].time <= sample.time.addingTimeInterval(-seconds) {
                sum -= sorted[start].watts
                start += 1
            }
            let covered = sample.time.timeIntervalSince(sorted[start].time)
            if start >= lastBreak, covered >= span {
                result.append(sum / Double(index - start + 1))
            }
        }
        return result
    }
}
