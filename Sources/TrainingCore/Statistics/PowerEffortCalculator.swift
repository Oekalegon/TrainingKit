import Foundation

/// Works out an activity's ``PowerEfforts``: its best mean power for several durations and its steady stretches (IOS-185).
///
/// The thresholds are starting values, tried only on made-up activities (see `docs/design/power-zones.md`); they want
/// tuning on real runs.
public struct PowerEffortCalculator: Sendable {
    /// The durations of the best mean powers, in seconds: 3, 5, 10, 20, 30 and 60 minutes.
    public static let durations: [TimeInterval] = [180, 300, 600, 1_200, 1_800, 3_600]
    /// The silence between two readings, in seconds, that ends a run of power: a pause. Two windows, so one lost
    /// window doesn't break an effort.
    public static let gapSeconds: TimeInterval = 2 * PowerSample.windowSeconds
    /// The last stretch of a best effort the heart rate is averaged over, in seconds.
    public static let endHeartRateSeconds: TimeInterval = 30
    /// Steady stretches only start after this many seconds, while the heart rate is still rising to the effort.
    public static let steadyStartSeconds: TimeInterval = 600
    /// Steady stretches end by this many seconds, before aerobic drift lifts the heart rate at the same power.
    public static let steadyEndSeconds: TimeInterval = 4_500
    /// The shortest steady stretch, in seconds.
    public static let steadyMinimumSeconds: TimeInterval = 180
    /// How far, as a fraction of the stretch's mean power, the 30-second power may stray in a steady stretch.
    public static let steadyTolerance = 0.08
    /// The heart rate of a stretch is read from this long after it starts, in seconds, to leave out the lag.
    public static let heartRateLagSeconds: TimeInterval = 60
    /// The rolling average, in readings, that the steadiness of the power is judged on: 30 seconds.
    static let smoothingCount = 6

    /// Creates a calculator.
    public init() {}

    /// The efforts of `activity`; `nil` without power readings.
    public func efforts(of activity: Activity) -> PowerEfforts? {
        guard let samples = activity.powerSamples?.filter({ $0.watts.isFinite && $0.watts >= 0 && $0.time >= activity.start }),
            !samples.isEmpty
        else { return nil }
        let runs = Self.runs(of: samples.sorted { $0.time < $1.time }, start: activity.start)
        return PowerEfforts(
            bestMeanPowers: Self.durations.compactMap { bestMeanPower(over: $0, in: runs, activity: activity) },
            steadyStretches: steadyStretches(in: runs, activity: activity))
    }

    /// One reading: seconds since the activity began, and the watts.
    private typealias Reading = (offset: TimeInterval, watts: Double)

    /// `samples` cut into runs where a gap of more than ``gapSeconds`` separates two readings.
    private static func runs(of samples: [PowerSample], start: Date) -> [[Reading]] {
        var runs: [[Reading]] = []
        var current: [Reading] = []
        for sample in samples {
            let reading = (offset: sample.time.timeIntervalSince(start), watts: sample.watts)
            if let last = current.last, reading.offset - last.offset > gapSeconds {
                runs.append(current)
                current = []
            }
            current.append(reading)
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    private func bestMeanPower(over duration: TimeInterval, in runs: [[Reading]], activity: Activity) -> BestMeanPower? {
        let count = Int((duration / PowerSample.windowSeconds).rounded())
        var best: (watts: Double, startOffset: TimeInterval, endOffset: TimeInterval)?
        for run in runs where run.count >= count {
            var sum = run[0..<count].reduce(0) { $0 + $1.watts }
            for first in 0...(run.count - count) {
                if first > 0 { sum += run[first + count - 1].watts - run[first - 1].watts }
                let mean = sum / Double(count)
                if best == nil || mean > best!.watts {
                    best = (mean, run[first].offset, run[first + count - 1].offset + PowerSample.windowSeconds)
                }
            }
        }
        guard let best else { return nil }
        let heartRate = Self.meanHeartRate(
            in: activity, from: best.endOffset - Self.endHeartRateSeconds, to: best.endOffset)
        return BestMeanPower(durationSeconds: duration, watts: best.watts, startOffset: best.startOffset, endHeartRate: heartRate)
    }

    private func steadyStretches(in runs: [[Reading]], activity: Activity) -> [SteadyStretch] {
        let track = ElapsedDistanceTrack(speed: activity.speed, start: activity.start)
        let grades = GradeSeries(activity: activity)
        var stretches: [SteadyStretch] = []
        func close(_ readings: ArraySlice<Reading>) {
            guard let first = readings.first, let last = readings.last else { return }
            let duration = last.offset + PowerSample.windowSeconds - first.offset
            let mean = readings.reduce(0) { $0 + $1.watts } / Double(readings.count)
            guard duration >= Self.steadyMinimumSeconds, mean > 0 else { return }
            let end = first.offset + duration
            stretches.append(SteadyStretch(
                startOffset: first.offset, duration: duration, meanWatts: mean,
                meanHeartRate: Self.meanHeartRate(in: activity, from: first.offset + Self.heartRateLagSeconds, to: end),
                meanSpeed: Self.meanSpeed(in: activity, from: first.offset, to: end),
                meanGrade: Self.meanGrade(of: readings, series: grades, track: track)))
        }
        for run in runs {
            let inside = run.filter {
                $0.offset >= Self.steadyStartSeconds && $0.offset + PowerSample.windowSeconds <= Self.steadyEndSeconds
            }
            guard !inside.isEmpty else { continue }
            var begin = 0
            var sum = 0.0
            for index in inside.indices {
                let count = index - begin
                if count >= Self.smoothingCount {
                    let mean = sum / Double(count)
                    let recent = inside[(index - Self.smoothingCount + 1)...index].reduce(0) { $0 + $1.watts } / Double(Self.smoothingCount)
                    if mean > 0, abs(recent - mean) > Self.steadyTolerance * mean {
                        close(inside[begin..<index])
                        begin = index
                        sum = 0
                    }
                }
                sum += inside[index].watts
            }
            close(inside[begin...])
        }
        return stretches
    }

    private static func meanHeartRate(in activity: Activity, from lower: TimeInterval, to upper: TimeInterval) -> Double? {
        let values = activity.heartRate.filter {
            let offset = $0.time.timeIntervalSince(activity.start)
            return offset >= lower && offset < upper && $0.bpm.isFinite && $0.bpm > 0
        }
        return values.isEmpty ? nil : values.reduce(0) { $0 + $1.bpm } / Double(values.count)
    }

    private static func meanSpeed(in activity: Activity, from lower: TimeInterval, to upper: TimeInterval) -> Double? {
        let values = activity.speed.filter {
            let offset = $0.time.timeIntervalSince(activity.start)
            return offset >= lower && offset < upper && $0.metersPerSecond.isFinite && $0.metersPerSecond >= 0
        }
        return values.isEmpty ? nil : values.reduce(0) { $0 + $1.metersPerSecond } / Double(values.count)
    }

    private static func meanGrade(of readings: ArraySlice<Reading>, series: GradeSeries?, track: ElapsedDistanceTrack) -> Double? {
        guard let series, !track.isEmpty else { return nil }
        let grades = readings.compactMap { reading in
            track.meters(atElapsed: reading.offset).map { series.grade(atElapsed: reading.offset, distance: $0) }
        }
        return grades.isEmpty ? nil : grades.reduce(0, +) / Double(grades.count)
    }
}
