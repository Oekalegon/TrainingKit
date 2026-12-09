import Foundation

/// Scores an activity against the workout it was planned as (IOS-125): how much of each step was done, and how
/// long it was spent in the step's target.
///
/// A pure function of its inputs; it reads no clock. The steps are the ones the Watch recorded
/// (``Activity/steps``), laid over the plan's steps by ``ActivityStepAligner``, so each recorded step gives
/// the window to judge. Time outside every recorded step (after the plan ended) is never judged.
///
/// The rules:
/// - **Completed.** A skipped step is 0. A time step is its recorded time over its planned time, a distance
///   step its recorded distance over its planned distance (the time, when no distance was recorded), both at
///   most 1. An open step that was recorded is 1. Skipped steps lower completed only.
/// - **On target.** Only steps with a heart-rate or pace target are judged; a power, effort or missing target is
///   not, and neither is a step with no readings. The heart rate or speed in force at a reading holds until the
///   next reading, for at most ``maximumReadingGap`` seconds; time with no reading is not judged, in or out of
///   the target.
/// - **Heart-rate steps** ignore the start of the step until the heart rate is first in the target, because
///   heart rate lags the effort: at most ``heartRateGracePerZone`` seconds for each zone between the heart rate
///   at the start of the step and the target's zone, and at most ``maximumHeartRateGrace``. When the heart rate at
///   the start is unknown, the maximum applies.
/// - **Pace steps** ignore the first ``paceSettleSeconds`` seconds and are then judged on the speed averaged over
///   the last ``paceAveragingSeconds`` seconds, so a single noisy reading does not move a step in or out.
///
/// Zone targets are turned into bpm with the zone settings in effect on the activity's day
/// (``StepTargetResolver/resolveBPM(_:on:athlete:)``).
public enum PlanAdherenceCalculator {
    /// The longest a reading is held until the next one, in seconds; a longer gap is not judged.
    public static let maximumReadingGap: TimeInterval = 30
    /// Seconds of the start of a heart-rate step ignored per zone of change.
    public static let heartRateGracePerZone: TimeInterval = 30
    /// The most seconds of the start of a heart-rate step that are ignored.
    public static let maximumHeartRateGrace: TimeInterval = 120
    /// Seconds ignored at the start of a pace step.
    public static let paceSettleSeconds: TimeInterval = 10
    /// The window, in seconds, the speed is averaged over to judge a pace step.
    public static let paceAveragingSeconds: TimeInterval = 10

    /// Scores `activity` against `workout`.
    ///
    /// - Parameters:
    ///   - activity: The activity; its heart rate, speed and recorded steps are read.
    ///   - workout: The workout it was planned as; its steps give the targets.
    ///   - athlete: Supplies the zone settings in effect on the activity's day and the pace model that
    ///     estimates a planned step's duration.
    /// - Returns: The score, or `nil` when the recorded steps cannot be laid over the workout (none were
    ///   recorded, or the plan was edited since): there is no way to tell where each step was.
    public static func score(_ activity: Activity, against workout: StructuredWorkout, athlete: AthleteProfile) -> PlanAdherence? {
        guard let aligned = ActivityStepAligner.align(activity.steps, with: workout) else { return nil }
        let planned = PaceHistory.expandedSteps(of: workout)

        let resolved = StepTargetResolver.resolveBPM(workout, on: activity.start, athlete: athlete).workout
        let zoneModel = athlete.heartRateZoneSettings(asOf: activity.start).map { HeartRateZoneModel(settings: $0) }
        let paceModel = athlete.paceModel(asOf: activity.start)
        let heartRate = activity.heartRate.sorted { $0.time < $1.time }
        let speed = activity.speed.sorted { $0.time < $1.time }

        var steps: [PlanAdherence.Step] = []
        for (expanded, recorded) in zip(planned, aligned) {
            let step = resolved.blocks[expanded.position.block].steps[expanded.position.step]
            let plannedSeconds = plannedSeconds(step, recorded: recorded, paceModel: paceModel, zoneModel: zoneModel)
            var scored: TimeInterval = 0
            var inTarget: TimeInterval = 0
            var judgement = PlanAdherence.Judgement.judged
            if let recorded {
                let window = recorded.start...max(recorded.start, recorded.end)
                switch step.target {
                case .heartRateRange(let low, let high):
                    (scored, inTarget) = heartRateTime(heartRate, in: window, target: low...high, zoneModel: zoneModel)
                case .pace(let range):
                    (scored, inTarget) = paceTime(speed, in: window, target: range)
                case .heartRateZone, .heartRateZoneRange:
                    judgement = .unresolvedTarget
                default:
                    judgement = .notTargeted
                }
                if judgement == .judged, scored <= 0 { judgement = .noReadings }
            } else {
                judgement = .skipped
            }
            steps.append(PlanAdherence.Step(
                block: expanded.position.block, step: expanded.position.step, repetition: expanded.repetition,
                kind: step.kind, plannedSeconds: plannedSeconds, recorded: recorded,
                completed: completed(step, recorded: recorded, plannedSeconds: plannedSeconds),
                scoredSeconds: scored, secondsInTarget: inTarget, judgement: judgement
            ))
        }
        return PlanAdherence(steps: steps)
    }

    /// The planned seconds of a step, the weight of its ``PlanAdherence/Step/completed``: a time goal as it is, a
    /// distance goal paced with the pace model and zone settings in force on the activity's day, and an open step
    /// as long as it was recorded (it has no plan of its own).
    private static func plannedSeconds(
        _ step: WorkoutStep, recorded: ActivityStep?, paceModel: PaceModel, zoneModel: HeartRateZoneModel?
    ) -> TimeInterval {
        switch step.goal {
        case .time(let seconds):
            return max(seconds, 0)
        case .distance(let meters):
            let zone = zoneModel?.zone(for: step.target) ?? HeartRateZoneModel.fallbackZone(for: step.target)
            return max(paceModel.duration(forMeters: meters, atZone: zone), 0)
        case .open:
            return max(recorded?.duration ?? WorkoutDurationEstimator().defaultOpenStepDuration, 0)
        }
    }

    private static func completed(_ step: WorkoutStep, recorded: ActivityStep?, plannedSeconds: TimeInterval) -> Double {
        guard let recorded else { return 0 }
        switch step.goal {
        case .open:
            return 1
        case .distance(let meters):
            if let distance = recorded.distanceMeters, meters > 0 { return min(max(distance / meters, 0), 1) }
            return plannedSeconds > 0 ? min(max(recorded.duration / plannedSeconds, 0), 1) : 1
        case .time(let seconds):
            return seconds > 0 ? min(max(recorded.duration / seconds, 0), 1) : 1
        }
    }

    // MARK: Heart rate

    /// The judged seconds and the seconds in `target` of a heart-rate step.
    private static func heartRateTime(
        _ samples: [HeartRateSample], in window: ClosedRange<Date>, target: ClosedRange<Double>, zoneModel: HeartRateZoneModel?
    ) -> (scored: TimeInterval, inTarget: TimeInterval) {
        let readings = samples.map { (time: $0.time, value: $0.bpm) }.filter { $0.value.isFinite && $0.value > 0 }
        let grace = heartRateGrace(readings, windowStart: window.lowerBound, target: target, zoneModel: zoneModel)
        let ignoredUntil = window.lowerBound.addingTimeInterval(grace)
        // The heart rate ends the ignored start at its first reading in the target.
        let firstIn = readings.first { $0.time >= window.lowerBound && $0.time <= window.upperBound && target.contains($0.value) }?.time
        let from = min(firstIn ?? ignoredUntil, ignoredUntil)
        guard from < window.upperBound else { return (0, 0) }
        return held(readings, in: from...window.upperBound) { target.contains($0) }
    }

    /// The seconds at the start of a heart-rate step that are ignored while the heart rate catches up.
    private static func heartRateGrace(
        _ readings: [(time: Date, value: Double)], windowStart: Date, target: ClosedRange<Double>, zoneModel: HeartRateZoneModel?
    ) -> TimeInterval {
        guard let zoneModel,
              let atStart = value(of: readings, at: windowStart),
              let startZone = zone(ofBPM: atStart, in: zoneModel),
              let targetZone = zone(ofBPM: (target.lowerBound + target.upperBound) / 2, in: zoneModel)
        else { return maximumHeartRateGrace }
        return min(Double(abs(targetZone - startZone)) * heartRateGracePerZone, maximumHeartRateGrace)
    }

    /// The zone 0...5 of a heart rate: 0 below zone 1, 5 from the bottom of zone 5 up.
    private static func zone(ofBPM bpm: Double, in model: HeartRateZoneModel) -> Int? {
        let ratio = model.deltaHRRatio(for: bpm)
        guard ratio.isFinite else { return nil }
        var zone = 0
        for candidate in 1...5 {
            guard let range = model.zoneRatioRange(candidate) else { return nil }
            if ratio >= range.lowerBound { zone = candidate }
        }
        return zone
    }

    // MARK: Pace

    /// The judged seconds and the seconds in `target` (seconds per kilometer) of a pace step.
    ///
    /// The speed is averaged over the last ``paceAveragingSeconds``, each reading weighted by how long it holds. Only
    /// the readings from `paceAveragingSeconds` before the judged part are read, so a long activity costs no more
    /// than the step. A speed below ``PaceHistory/minimumMovingSpeed`` is a stop and is not judged.
    private static func paceTime(
        _ samples: [SpeedSample], in window: ClosedRange<Date>, target: ClosedRange<Double>
    ) -> (scored: TimeInterval, inTarget: TimeInterval) {
        let from = window.lowerBound.addingTimeInterval(paceSettleSeconds)
        guard from < window.upperBound else { return (0, 0) }
        let relevantFrom = from.addingTimeInterval(-paceAveragingSeconds)
        let readings = samples
            .filter { $0.time >= relevantFrom && $0.time <= window.upperBound && $0.metersPerSecond.isFinite && $0.metersPerSecond >= 0 }
            .map { (time: $0.time, value: $0.metersPerSecond) }
        // How long each reading holds, for weighting; the last one repeats the one before it.
        let weights: [Double] = readings.indices.map { index in
            if index + 1 < readings.count { return min(readings[index + 1].time.timeIntervalSince(readings[index].time), maximumReadingGap) }
            return index > 0 ? min(readings[index].time.timeIntervalSince(readings[index - 1].time), maximumReadingGap) : 1
        }
        var averaged: [(time: Date, value: Double)] = []
        var low = 0
        for index in readings.indices {
            let cutoff = readings[index].time.addingTimeInterval(-paceAveragingSeconds)
            while readings[low].time <= cutoff { low += 1 }
            var weighted = 0.0
            var total = 0.0
            for inner in low...index {
                weighted += readings[inner].value * weights[inner]
                total += weights[inner]
            }
            averaged.append((readings[index].time, total > 0 ? weighted / total : readings[index].value))
        }
        return held(averaged, in: from...window.upperBound) { speed in
            guard speed >= PaceHistory.minimumMovingSpeed else { return nil }
            return target.contains(1000 / speed)
        }
    }

    // MARK: Shared

    /// Each reading holds until the next, for at most ``maximumReadingGap``; the part of that inside `window` is
    /// judged. Returns the judged seconds and those where `isIn` holds; `isIn` returns `nil` for a reading that is not
    /// judged.
    private static func held(
        _ readings: [(time: Date, value: Double)], in window: ClosedRange<Date>, isIn: (Double) -> Bool?
    ) -> (scored: TimeInterval, inTarget: TimeInterval) {
        var scored: TimeInterval = 0
        var inTarget: TimeInterval = 0
        for (index, reading) in readings.enumerated() {
            let next = index + 1 < readings.count ? readings[index + 1].time : window.upperBound
            let end = min(next, reading.time.addingTimeInterval(maximumReadingGap), window.upperBound)
            let start = max(reading.time, window.lowerBound)
            guard end > start else { continue }
            guard let isInTarget = isIn(reading.value) else { continue }
            let seconds = end.timeIntervalSince(start)
            scored += seconds
            if isInTarget { inTarget += seconds }
        }
        return (scored, inTarget)
    }

    /// The value in force at `time`: the reading at or just before it, or the next one if it is within the gap.
    private static func value(of readings: [(time: Date, value: Double)], at time: Date) -> Double? {
        if let before = readings.last(where: { $0.time <= time }), time.timeIntervalSince(before.time) <= maximumReadingGap {
            return before.value
        }
        if let after = readings.first(where: { $0.time >= time }), after.time.timeIntervalSince(time) <= maximumReadingGap {
            return after.value
        }
        return nil
    }
}
