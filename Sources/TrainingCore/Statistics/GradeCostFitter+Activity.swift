import Foundation

extension GradeCostFitter.Run {
    /// The seconds each step of a run covers.
    public static let stepSeconds: TimeInterval = 5
    /// The slowest speed, in metres per second, that counts as running; slower steps (standing, a pause) are left out. The
    /// fit still lets the heart rate settle across them, since a step carries the time since the one before.
    static let minimumSpeed = 0.5
    /// The furthest a heart-rate reading may be from a step's middle to be used for it.
    static let heartRateReach: TimeInterval = 6
    /// The distance, in metres, a step's grade is taken over: three times ``GradeSeries/window``. A watch's barometer
    /// wobbles by a metre or two, which over 50 m reads as a grade of ±2–4 % and would fill the fit with steep ground that
    /// isn't there; over 150 m it stays under the steep limit, and real climbs of a few hundred metres still show.
    static let gradeWindow = 150.0

    /// The run steps of `activity` for the grade-cost fit (IOS-189), or `nil` unless it is a run with speed, altitude and
    /// heart-rate readings.
    ///
    /// The run is cut into steps of ``stepSeconds``. Each has the mean speed over it, the grade around its middle (from
    /// ``GradeSeries``, over a wider window than elsewhere, so a barometer wobble doesn't read as slope) and the heart-rate reading nearest its middle, within
    /// `heartRateReach`. Steps with no heart rate, or below `minimumSpeed`, are left out.
    public init?(activity: Activity) {
        guard activity.sport == .running, !activity.heartRate.isEmpty else { return nil }
        let track = ElapsedDistanceTrack(speed: activity.speed, start: activity.start)
        guard let series = GradeSeries(elevation: activity.elevationSamples ?? [], start: activity.start, track: track),
            let first = track.elapsed.first, let last = track.elapsed.last
        else { return nil }
        let heartRate = activity.heartRate
            .filter { $0.bpm.isFinite && $0.bpm > 0 }
            .sorted { $0.time < $1.time }
            .map { (offset: $0.time.timeIntervalSince(activity.start), bpm: $0.bpm) }
        guard !heartRate.isEmpty else { return nil }
        var steps: [GradeCostFitter.Step] = []
        var nearest = 0
        var start = first
        while start + Self.stepSeconds <= last {
            let end = start + Self.stepSeconds, middle = start + Self.stepSeconds / 2
            defer { start = end }
            guard let from = track.meters(atElapsed: start), let to = track.meters(atElapsed: end) else { continue }
            let speed = (to - from) / Self.stepSeconds
            guard speed >= Self.minimumSpeed else { continue }
            while nearest + 1 < heartRate.count, abs(heartRate[nearest + 1].offset - middle) <= abs(heartRate[nearest].offset - middle) {
                nearest += 1
            }
            guard abs(heartRate[nearest].offset - middle) <= Self.heartRateReach else { continue }
            steps.append(GradeCostFitter.Step(
                elapsed: end, duration: Self.stepSeconds, speed: speed,
                grade: series.grade(atElapsed: middle, distance: (from + to) / 2, window: Self.gradeWindow), heartRate: heartRate[nearest].bpm))
        }
        guard !steps.isEmpty else { return nil }
        self.init(steps: steps)
    }
}
