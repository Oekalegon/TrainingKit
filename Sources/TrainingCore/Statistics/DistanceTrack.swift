import Foundation

/// Distance covered over time, integrated from an ``Activity/speed`` stream — used by
/// ``PaceHistory`` to find how far an activity went in a stretch of time and when it reached a
/// distance.
struct DistanceTrack: Sendable {
    /// A stretch between two consecutive speed samples.
    struct Segment: Sendable {
        let start: Date
        let seconds: Double
        let meters: Double
    }

    /// Each sample's time and the meters covered up to it.
    private let times: [Date]
    private let cumulativeMeters: [Double]
    /// The stretches that count as moving: every pair of consecutive samples no further apart than
    /// the gap threshold.
    let segments: [Segment]

    /// Integrates `speed` (sorted by time) with the trapezoid rule; a gap longer than
    /// `gapThresholdSeconds` adds no distance.
    init(speed: [SpeedSample], gapThresholdSeconds: TimeInterval) {
        var times: [Date] = []
        var cumulative: [Double] = []
        var segments: [Segment] = []
        var total = 0.0
        for (index, sample) in speed.enumerated() {
            if index > 0 {
                let previous = speed[index - 1]
                let seconds = sample.time.timeIntervalSince(previous.time)
                if seconds > 0, seconds <= gapThresholdSeconds {
                    let meters = max(0, (previous.metersPerSecond + sample.metersPerSecond) / 2 * seconds)
                    total += meters
                    segments.append(Segment(start: previous.time, seconds: seconds, meters: meters))
                }
            }
            times.append(sample.time)
            cumulative.append(total)
        }
        self.times = times
        self.cumulativeMeters = cumulative
        self.segments = segments
    }

    /// Meters covered over the whole stream.
    var totalMeters: Double { cumulativeMeters.last ?? 0 }

    /// Meters covered by `time`, interpolated between samples and clamped to the stream's ends.
    func meters(at time: Date) -> Double {
        guard let first = times.first, let last = times.last else { return 0 }
        if time <= first { return 0 }
        if time >= last { return totalMeters }
        var low = 0
        var high = times.count - 1
        while high - low > 1 {
            let mid = (low + high) / 2
            if times[mid] <= time { low = mid } else { high = mid }
        }
        let span = times[high].timeIntervalSince(times[low])
        guard span > 0 else { return cumulativeMeters[high] }
        let fraction = time.timeIntervalSince(times[low]) / span
        return cumulativeMeters[low] + (cumulativeMeters[high] - cumulativeMeters[low]) * fraction
    }

    /// The time and distance spent moving at `minimumSpeed` or faster between `start` and `end`:
    /// every segment at that speed, counted by how much of it falls inside the interval.
    func moving(from start: Date, to end: Date, minimumSpeed: Double) -> (seconds: Double, meters: Double) {
        guard end > start else { return (0, 0) }
        var seconds = 0.0
        var meters = 0.0
        for segment in segments where segment.meters / segment.seconds >= minimumSpeed {
            let segmentEnd = segment.start.addingTimeInterval(segment.seconds)
            let overlap = min(end, segmentEnd).timeIntervalSince(max(start, segment.start))
            guard overlap > 0 else { continue }
            seconds += overlap
            meters += segment.meters * overlap / segment.seconds
        }
        return (seconds, meters)
    }

    /// When the distance covered first reaches `meters`, or `nil` if it never does.
    func time(reaching meters: Double) -> Date? {
        guard let index = cumulativeMeters.firstIndex(where: { $0 >= meters }) else { return nil }
        guard index > 0 else { return times[0] }
        let previous = cumulativeMeters[index - 1]
        let gained = cumulativeMeters[index] - previous
        guard gained > 0 else { return times[index] }
        let fraction = (meters - previous) / gained
        return times[index - 1].addingTimeInterval(times[index].timeIntervalSince(times[index - 1]) * fraction)
    }

    /// The shortest stretch of time in which `meters` were covered, or `nil` if the whole stream is
    /// shorter than that. Of equally fast stretches the earliest wins.
    ///
    /// Distance is linear between samples, so the shortest stretch starts or ends on a sample; both
    /// are tried, each with one pointer that only moves forward.
    func fastestStretch(meters: Double) -> (start: Date, seconds: TimeInterval)? {
        guard meters > 0, totalMeters >= meters - Self.tolerance else { return nil }
        var best: (start: Date, seconds: TimeInterval)?
        func offer(_ start: Date, _ end: Date) {
            let seconds = end.timeIntervalSince(start)
            if seconds > 0, seconds < (best?.seconds ?? .infinity) - Self.tolerance { best = (start, seconds) }
        }

        // Starting on a sample: end at the first moment the distance is reached.
        var end = 0
        for start in times.indices {
            let target = cumulativeMeters[start] + meters
            while end < times.count, cumulativeMeters[end] < target - Self.tolerance { end += 1 }
            guard end < times.count else { break }
            offer(times[start], time(between: end - 1, and: end, at: target))
        }

        // Ending on a sample: start at the last moment the distance still fits.
        var start = 0
        for end in times.indices {
            let target = cumulativeMeters[end] - meters
            guard target >= -Self.tolerance else { continue }
            while start + 1 < end, cumulativeMeters[start + 1] <= target + Self.tolerance { start += 1 }
            offer(time(between: start, and: start + 1, at: target), times[end])
        }
        return best
    }

    /// Rounding slack, in meters or seconds, for sums of many small stretches.
    private static let tolerance = 1e-6

    /// When `meters` were covered, interpolated between two neighbouring samples.
    private func time(between lower: Int, and upper: Int, at meters: Double) -> Date {
        let gained = cumulativeMeters[upper] - cumulativeMeters[lower]
        guard gained > 0 else { return times[upper] }
        let fraction = min(max((meters - cumulativeMeters[lower]) / gained, 0), 1)
        return times[lower].addingTimeInterval(times[upper].timeIntervalSince(times[lower]) * fraction)
    }
}
