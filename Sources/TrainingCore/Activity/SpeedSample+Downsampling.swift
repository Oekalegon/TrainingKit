import Foundation

extension Array where Element == SpeedSample {
    /// The samples averaged over consecutive windows of `seconds`, one sample per window that has any.
    ///
    /// A Watch records running speed every second or so; an hour-long run is thousands of samples that
    /// `DistanceTrack` and the pace chart gain nothing from, and that every stored activity would
    /// carry. A window's sample sits at the mean of its times and holds the mean of its speeds, so the
    /// distance integrated from the result stays close to the original's, and a pause (a window with
    /// no samples) stays a gap.
    ///
    /// - Parameter seconds: The window length; a value of zero or less returns the samples unchanged.
    /// - Returns: The averaged samples in time order, from windows counted from the earliest sample.
    public func downsampled(everySeconds seconds: TimeInterval) -> [SpeedSample] {
        guard seconds > 0, count > 1 else { return self }
        return WindowAverage.average(map { ($0.time, $0.metersPerSecond) }, everySeconds: seconds)
            .map { SpeedSample(time: $0.time, metersPerSecond: $0.value) }
    }
}
