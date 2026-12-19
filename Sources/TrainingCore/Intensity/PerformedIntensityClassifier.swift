import Foundation

/// Classifies a completed ``Activity``'s intensity from its recorded heart rate.
///
/// Heart rate is a lagged, noisy view of effort, so it is cleaned before it is compared to the
/// zones:
///
/// 1. It is resampled onto a regular grid within each uninterrupted stretch of samples (gaps
///    longer than ``gapThresholdSeconds`` are pauses and are excluded, as for time in zone).
/// 2. It is smoothed over about half a minute to suppress sensor noise. This matters more than it
///    looks: the next step differentiates the signal, which amplifies whatever noise is left.
/// 3. The lag is undone by treating heart rate as a first-order response to effort:
///    `effort = heartRate + lag × d(heartRate)/dt`. A rise is credited to the interval that caused
///    it instead of the recovery after, and a slow fall is not mistaken for continued effort.
/// 4. Only stretches that last at least ``IntensityClassifierParameters/minimumExcursionSeconds``
///    count as hard (zones 4–5) or moderate (zone 3), so brief drifts and spikes are ignored.
///
/// Samples that are not finite or not positive are dropped before any of this, as a gap.
///
/// For a run with a speed stream, the fast stretches found by ``PaceBoutDetector`` (judged on grade-adjusted speed, so
/// hill reps are found and a hilly easy run is not full of false ones, IOS-183) add what the debounce dropped: a bout
/// shorter than ``IntensityClassifierParameters/minimumExcursionSeconds`` still counts where its lag-corrected heart rate
/// reached zone 3 or more. Pace finds the structure and heart rate decides the magnitude; a bout the heart rate doesn't
/// corroborate counts for nothing, and pace never raises an effort the heart rate didn't reach.
///
/// The result goes through the same ladder as ``PlannedIntensityClassifier``, so a planned and a
/// performed session are directly comparable.
public struct PerformedIntensityClassifier: Sendable {
    /// The thresholds applied to the session's time in zones.
    public var parameters: IntensityClassifierParameters
    /// Finds the fast stretches of a run from its speed (IOS-183).
    public var paceBouts: PaceBoutDetector
    /// Gaps between consecutive heart-rate samples longer than this are treated as a pause.
    public var gapThresholdSeconds: TimeInterval

    /// The spacing of the resampled heart-rate grid, in seconds.
    static let gridSeconds: TimeInterval = 5
    /// How many grid points the smoothing moving average spans (centred): 7 × 5 s = 35 s. Narrower
    /// windows leave enough noise after the lag correction's differentiation to break up a steady
    /// effort (an easy run read as recovery) and to inflate a step's effort above its true zone.
    private static let smoothingPoints = 7

    /// Creates a classifier.
    ///
    /// - Parameters:
    ///   - parameters: The thresholds applied to the session's time in zones.
    ///   - gapThresholdSeconds: Gaps longer than this are excluded; defaults to the 60 seconds
    ///     ``StatisticsCalculator`` uses, so time in zone and intensity agree on what counts.
    ///   - paceBouts: Finds a run's fast stretches from its speed; pass one with a huge `minimumSpeedGain` to ignore pace.
    public init(
        parameters: IntensityClassifierParameters = IntensityClassifierParameters(),
        gapThresholdSeconds: TimeInterval = 60,
        paceBouts: PaceBoutDetector = PaceBoutDetector()
    ) {
        self.parameters = parameters
        self.paceBouts = paceBouts
        self.gapThresholdSeconds = gapThresholdSeconds
    }

    /// Classifies `activity` for `athlete`, or returns `nil` when there is nothing to go on.
    ///
    /// Uses the athlete's zone settings effective on `activity.start`. Without heart-rate data
    /// (or without recorded zone settings) it falls back to the activity's
    /// ``Activity/perceivedExertion`` (Borg CR10) with ``IntensityAssessment/Confidence/low``
    /// confidence, and returns `nil` if that is missing too. Confidence is at best
    /// ``IntensityAssessment/Confidence/medium`` for heart rate alone, and ``IntensityAssessment/Confidence/low``
    /// when the samples cover less than half of the activity.
    public func assess(_ activity: Activity, athlete: AthleteProfile) -> IntensityAssessment? {
        guard let context = zoneContext(for: activity, athlete: athlete) else {
            return exertionAssessment(for: activity)
        }
        return assess(activity, context: context, series: effortSeries(for: activity, settings: context.settings))
    }

    /// Heart rate corroborates a bout when its median zone in the bout's window reaches this: tempo.
    private static let corroboratingZone = 3

    /// The zone settings in force on an activity's start, and what is derived from them.
    struct ZoneContext {
        let settings: HeartRateZoneSettings
        let model: HeartRateZoneModel
        let boundaries: [Double]
        /// The grade-cost curve in effect on the activity's day (IOS-189), for the grade-adjusted speed of its pace bouts.
        let gradeModel: PersonalGradeCostModel
    }

    /// The athlete's zone context as of `activity.start`, or `nil` when none is recorded.
    func zoneContext(for activity: Activity, athlete: AthleteProfile) -> ZoneContext? {
        guard let settings = athlete.heartRateZoneSettings(asOf: activity.start) else { return nil }
        let model = HeartRateZoneModel(settings: settings)
        guard let boundaries = TimeInZoneBuilder.zoneBoundaries(model) else { return nil }
        return ZoneContext(
            settings: settings, model: model, boundaries: boundaries,
            gradeModel: athlete.gradeCostModel(asOf: activity.start))
    }

    /// Classifies `activity` from an effort series already computed for it, so a caller that needs
    /// the series too (``PlanGuidedIntensityClassifier``) computes it once.
    func assess(_ activity: Activity, context: ZoneContext, series: [EffortSeries]) -> IntensityAssessment? {
        var totalSeconds: TimeInterval = 0
        var hardSeconds: TimeInterval = 0
        var moderateSeconds: TimeInterval = 0
        var aboveFirstZoneSeconds: TimeInterval = 0

        let sets = paceBouts.sets(in: activity, gradeModel: context.gradeModel)
        var corroboratedSeconds: TimeInterval = 0

        for run in series {
            let zones = run.bpm.map {
                TimeInZoneBuilder.zone(for: context.model.deltaHRRatio(for: $0), boundaries: context.boundaries)
            }
            guard zones.count >= 2 else { continue }

            var hard = sustained(zones, where: { $0 >= 4 })
            var tempoOrAbove = sustained(zones, where: { $0 >= 3 })
            let aerobicOrAbove = sustained(zones, where: { $0 >= 2 })
            for set in sets {
                let credited = corroboratedPoints(of: set, in: zones, runStart: run.start, activityStart: activity.start)
                guard let zone = credited.zone else { continue }
                for index in credited.indices {
                    if zone >= 4 { hard[index] = true }
                    tempoOrAbove[index] = true
                }
                corroboratedSeconds += Double(credited.indices.count) * Self.gridSeconds
            }

            // n grid points bound n − 1 intervals, each attributed to the zone at its start, so a
            // run's total is its real length rather than one grid step too long.
            totalSeconds += Double(zones.count - 1) * Self.gridSeconds
            for index in zones.indices.dropLast() {
                if hard[index] {
                    hardSeconds += Self.gridSeconds
                } else if tempoOrAbove[index] {
                    moderateSeconds += Self.gridSeconds
                }
                if aerobicOrAbove[index] {
                    aboveFirstZoneSeconds += Self.gridSeconds
                }
            }
        }

        guard totalSeconds > 0 else { return exertionAssessment(for: activity) }

        let category = parameters.category(
            totalSeconds: totalSeconds,
            hardSeconds: hardSeconds,
            moderateSeconds: moderateSeconds,
            aboveFirstZoneSeconds: aboveFirstZoneSeconds
        )
        let coverage = totalSeconds / max(activity.duration, totalSeconds)
        // Two independent sources agree when the bouts the speed found account for most of the effort the heart rate
        // credited: that is what lifts the confidence, never the category.
        let credited = hardSeconds + moderateSeconds
        let corroborated = credited > 0 && corroboratedSeconds >= 0.5 * credited
        return IntensityAssessment(
            category: category,
            source: .measured,
            confidence: coverage >= 0.5 ? (corroborated ? .high : .medium) : .low,
            hardSeconds: hardSeconds,
            moderateSeconds: moderateSeconds
        )
    }

    /// The grid points of `set` that heart rate corroborates, and the zone it reached, or no zone when it didn't reach
    /// ``corroboratingZone``.
    ///
    /// A lone bout, and a set of long bouts, are judged by the median zone over them. A set of several *short* bouts is
    /// judged by a high percentile instead: its recoveries are too short for the heart rate to fall, so it hovers between
    /// the reps' level and the recoveries' and the median would read 10 × 20 s with 20 s rest a zone too low; what the set
    /// reached is what its last reps peaked at. Long bouts don't hover, and a steady tempo run whose speed wanders can join
    /// into a set minutes long, whose brief excursions into zone 4 must not make all of it hard.
    private func corroboratedPoints(
        of set: PaceBoutSet, in zones: [Int], runStart: Date, activityStart: Date
    ) -> (indices: Range<Int>, zone: Int?) {
        let offset = runStart.timeIntervalSince(activityStart)
        let lower = max(Int(((set.start - offset) / Self.gridSeconds).rounded(.up)), 0)
        let upper = min(Int(((set.end - offset) / Self.gridSeconds).rounded(.down)), zones.count - 1)
        guard lower < upper else { return (0..<0, nil) }
        let window = zones[lower..<upper].sorted()
        let isShortReps = set.boutCount > 1 && set.duration / Double(set.boutCount) <= Self.shortRepSeconds
        let position = isShortReps ? Int(Double(window.count - 1) * Self.setPercentile) : window.count / 2
        let reached = window[position]
        return (lower..<upper, reached >= Self.corroboratingZone ? reached : nil)
    }

    /// The percentile of a set of short reps' zones that says what it reached.
    private static let setPercentile = 0.8
    /// A set whose bouts, rests included, average at most this long, in seconds, is a set of short reps (10 × 20 s with
    /// 20 s rest averages 40 s).
    private static let shortRepSeconds: TimeInterval = 60

    // MARK: - Heart-rate cleaning

    /// Splits `samples` into stretches with no gap longer than ``gapThresholdSeconds``, dropping
    /// samples that are not a finite positive bpm or that share a timestamp, and stretches too
    /// short to interpolate.
    private func uninterruptedRuns(of samples: [HeartRateSample]) -> [[HeartRateSample]] {
        let sorted = samples
            .filter { $0.bpm.isFinite && $0.bpm > 0 }
            .sorted { $0.time < $1.time }
        var runs: [[HeartRateSample]] = []
        var current: [HeartRateSample] = []
        for sample in sorted {
            guard let last = current.last else {
                current = [sample]
                continue
            }
            let dt = sample.time.timeIntervalSince(last.time)
            if dt <= 0 { continue }
            if dt > gapThresholdSeconds {
                if current.count >= 2 { runs.append(current) }
                current = [sample]
            } else {
                current.append(sample)
            }
        }
        if current.count >= 2 { runs.append(current) }
        return runs
    }

    /// A lag-corrected effort series, in bpm, on the regular grid starting at `start`.
    struct EffortSeries: Sendable {
        let start: Date
        let bpm: [Double]
    }

    /// The lag-corrected effort over each uninterrupted stretch of the activity's heart rate.
    func effortSeries(for activity: Activity, settings: HeartRateZoneSettings) -> [EffortSeries] {
        uninterruptedRuns(of: activity.heartRate).compactMap { run in
            guard let first = run.first else { return nil }
            return EffortSeries(start: first.time, bpm: effort(for: run, settings: settings))
        }
    }

    /// The lag-corrected effort, in bpm, on the regular grid over `run`.
    private func effort(for run: [HeartRateSample], settings: HeartRateZoneSettings) -> [Double] {
        let smoothed = smooth(resample(run))
        let lag = parameters.heartRateLagSeconds
        guard lag > 0, smoothed.count > 1 else { return smoothed }

        let last = smoothed.count - 1
        return smoothed.indices.map { index in
            let before = max(index - 1, 0)
            let after = min(index + 1, last)
            let slope = (smoothed[after] - smoothed[before]) / (Double(after - before) * Self.gridSeconds)
            let effort = smoothed[index] + lag * slope
            return min(max(effort, settings.restingHeartRateBPM), settings.maxHeartRateBPM)
        }
    }

    /// Linearly interpolated bpm every ``gridSeconds`` from the run's first to last sample.
    private func resample(_ run: [HeartRateSample]) -> [Double] {
        guard let first = run.first, let last = run.last else { return [] }
        let duration = last.time.timeIntervalSince(first.time)
        let count = Int(duration / Self.gridSeconds) + 1
        var result: [Double] = []
        result.reserveCapacity(count)

        var segment = 0
        for step in 0..<count {
            let time = first.time.addingTimeInterval(Double(step) * Self.gridSeconds)
            while segment < run.count - 2, run[segment + 1].time < time {
                segment += 1
            }
            let start = run[segment]
            let end = run[segment + 1]
            let span = end.time.timeIntervalSince(start.time)
            let fraction = min(max(time.timeIntervalSince(start.time) / span, 0), 1)
            result.append(start.bpm + (end.bpm - start.bpm) * fraction)
        }
        return result
    }

    /// A centred moving average, narrowed at the ends.
    private func smooth(_ values: [Double]) -> [Double] {
        let half = Self.smoothingPoints / 2
        return values.indices.map { index in
            let lower = max(index - half, 0)
            let upper = min(index + half, values.count - 1)
            let window = values[lower...upper]
            return window.reduce(0, +) / Double(window.count)
        }
    }

    /// Marks the points that belong to a stretch of consecutive points satisfying `predicate`
    /// lasting at least ``IntensityClassifierParameters/minimumExcursionSeconds``.
    private func sustained(_ zones: [Int], where predicate: (Int) -> Bool) -> [Bool] {
        var marks = [Bool](repeating: false, count: zones.count)
        var start = 0
        while start < zones.count {
            guard predicate(zones[start]) else {
                start += 1
                continue
            }
            var end = start
            while end < zones.count, predicate(zones[end]) { end += 1 }
            if Double(end - start) * Self.gridSeconds >= parameters.minimumExcursionSeconds {
                for index in start..<end { marks[index] = true }
            }
            start = end
        }
        return marks
    }

    // MARK: - Perceived exertion fallback

    /// The session's category from a whole-session Borg CR10 rating, for activities without usable
    /// heart rate: 1–2 very low, 3–4 low, 5–6 medium, 7 and up high.
    private func exertionAssessment(for activity: Activity) -> IntensityAssessment? {
        guard let exertion = activity.perceivedExertion else { return nil }
        let category: IntensityCategory
        switch exertion {
        case ...2: category = .veryLow
        case 3...4: category = .low
        case 5...6: category = .medium
        default: category = .high
        }
        return IntensityAssessment(category: category, source: .measured, confidence: .low, hardSeconds: 0, moderateSeconds: 0)
    }
}
