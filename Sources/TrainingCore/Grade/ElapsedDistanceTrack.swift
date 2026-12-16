import Foundation

/// The distance covered over time, worked out from an activity's speed readings: each piece between two readings
/// adds their mean speed times the time between them, and a silence (a pause) adds nothing.
struct ElapsedDistanceTrack: Sendable, Equatable {
    /// The shortest silence, in seconds, that counts as a pause.
    static let gapSeconds: TimeInterval = 30

    /// Seconds since the activity began, per speed reading, in order.
    let elapsed: [Double]
    /// The metres covered up to each reading.
    let meters: [Double]
    /// The seconds spent moving up to each reading (not counting a pause).
    let movingSeconds: [Double]

    /// The track of `speed` (in any order) for an activity that began at `start`; empty with fewer than two usable readings.
    init(speed: [SpeedSample], start: Date) {
        let samples = speed.filter { $0.metersPerSecond.isFinite && $0.metersPerSecond >= 0 }.sorted { $0.time < $1.time }
        guard samples.count > 1 else {
            elapsed = []
            meters = []
            movingSeconds = []
            return
        }
        let times = samples.map { $0.time.timeIntervalSince(start) }
        let gap = Self.gapThreshold(ofElapsed: times)
        var meters = [0.0]
        var moving = [0.0]
        for index in samples.indices.dropFirst() {
            let dt = times[index] - times[index - 1]
            if dt > 0, dt <= gap {
                meters.append(meters[index - 1] + (samples[index - 1].metersPerSecond + samples[index].metersPerSecond) / 2 * dt)
                moving.append(moving[index - 1] + dt)
            } else {
                meters.append(meters[index - 1])
                moving.append(moving[index - 1])
            }
        }
        elapsed = times
        self.meters = meters
        movingSeconds = moving
    }

    var isEmpty: Bool { elapsed.isEmpty }
    /// The metres covered over the whole track.
    var totalMeters: Double { meters.last ?? 0 }

    /// The silence, in seconds, after which a new stretch starts: ``gapSeconds``, or five times the readings' usual
    /// spacing when that is longer, so a source that records every few seconds doesn't break at each reading.
    static func gapThreshold(ofElapsed times: [TimeInterval]) -> TimeInterval {
        var intervals: [TimeInterval] = []
        intervals.reserveCapacity(times.count)
        for index in times.indices.dropFirst() {
            let interval = times[index] - times[index - 1]
            if interval > 0 { intervals.append(interval) }
        }
        guard !intervals.isEmpty else { return gapSeconds }
        intervals.sort()
        return max(gapSeconds, intervals[intervals.count / 2] * 5)
    }

    /// The metres covered `seconds` into the activity, interpolated and held at the ends; `nil` for an empty track.
    func meters(atElapsed seconds: Double) -> Double? {
        guard let first = elapsed.first, let last = elapsed.last else { return nil }
        if seconds <= first { return 0 }
        if seconds >= last { return totalMeters }
        var low = 0
        var high = elapsed.count - 1
        while high - low > 1 {
            let mid = (low + high) / 2
            if elapsed[mid] <= seconds { low = mid } else { high = mid }
        }
        let span = elapsed[high] - elapsed[low]
        guard span > 0 else { return meters[high] }
        return meters[low] + (meters[high] - meters[low]) * (seconds - elapsed[low]) / span
    }
}
