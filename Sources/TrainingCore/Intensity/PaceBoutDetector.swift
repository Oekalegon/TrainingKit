import Foundation

/// A stretch of a run that was clearly faster than the rest of it, found from the speed stream (IOS-183).
public struct PaceBout: Sendable, Equatable {
    /// Seconds from the activity's start to the bout's first moment.
    public let start: TimeInterval
    /// Seconds from the activity's start to the bout's last moment.
    public let end: TimeInterval
    /// The grade-adjusted speed over the bout, in metres per second.
    public let speed: Double

    /// How long the bout lasted.
    public var duration: TimeInterval { end - start }
}

/// Bouts run together by recoveries too short to recover in: 10 × 20 s with 20 s rest is one 7 minute effort, not ten
/// short ones (IOS-183). A lone bout is a set of one.
public struct PaceBoutSet: Sendable, Equatable {
    /// Seconds from the activity's start to the first bout's start.
    public let start: TimeInterval
    /// Seconds from the activity's start to the last bout's end.
    public let end: TimeInterval
    /// How many bouts it holds.
    public let boutCount: Int

    /// How long the set lasted, recoveries between its bouts included.
    public var duration: TimeInterval { end - start }
}

/// Finds the bouts of a run: the fast stretches of an interval session, a fartlek, a fast finish (IOS-183, phase 4 of
/// ``PerformedIntensityClassifier``, "pace as structure evidence").
///
/// Heart rate lags effort by half a minute or more, so it blurs short reps; speed answers at once and says *where* the
/// structure is. Raw pace misleads on hills (a hill rep is slow, the descent after it fast), so a bout is judged on the
/// **grade-adjusted** speed (``GradeAdjustedPace``): the speed the same effort would give on flat ground. A run without
/// altitude is judged on its plain speed.
///
/// A bout is a stretch of at least ``minimumBoutSeconds`` (shorter than a heart rate can show, but not a sprint) whose
/// speed, smoothed over ``smoothingSeconds``, is at least ``minimumSpeedGain`` faster than the run's *easy baseline*, the ``baselinePercentile`` of the run's moving speeds. The
/// baseline comes from the run itself, so the detector needs no threshold pace (open question 2 of the design) and a slow
/// runner's easy jog is no more a bout than a fast runner's.
///
/// Pace alone never decides intensity: ``PerformedIntensityClassifier`` credits a bout only where the lag-corrected heart
/// rate reached zone 3 or more.
public struct PaceBoutDetector: Sendable {
    /// The window the speed is averaged over, in seconds.
    public var smoothingSeconds: TimeInterval
    /// The shortest stretch that counts as a bout, in seconds.
    public var minimumBoutSeconds: TimeInterval
    /// The share of the run's moving time that is "easy": a bout is measured against the speed this far up the sorted speeds.
    public var baselinePercentile: Double
    /// How much faster than the baseline a bout is at least, as a share of it (0.15 is 15 % faster).
    public var minimumSpeedGain: Double
    /// Bouts with a recovery between them no longer than this, in seconds, belong to one ``PaceBoutSet``: heart rate
    /// can't recover in that time (it lags effort by about half a minute), and neither can the athlete.
    public var maximumRecoverySeconds: TimeInterval
    /// Slower than this, in metres per second, is standing or walking to a stop, not running.
    public var minimumMovingSpeed: Double

    /// The spacing of the speed grid, in seconds.
    static let gridSeconds: TimeInterval = 5

    /// Creates a detector; the defaults are starting values to tune against real runs.
    public init(
        smoothingSeconds: TimeInterval = 10, minimumBoutSeconds: TimeInterval = 15,
        baselinePercentile: Double = 0.35, minimumSpeedGain: Double = 0.15, minimumMovingSpeed: Double = 0.5,
        maximumRecoverySeconds: TimeInterval = 30
    ) {
        self.smoothingSeconds = smoothingSeconds.isFinite ? max(smoothingSeconds, Self.gridSeconds) : 10
        self.minimumBoutSeconds = minimumBoutSeconds.isFinite ? max(minimumBoutSeconds, Self.gridSeconds) : 15
        self.baselinePercentile = baselinePercentile.isFinite ? min(max(baselinePercentile, 0), 1) : 0.35
        self.minimumSpeedGain = minimumSpeedGain.isFinite ? max(minimumSpeedGain, 0) : 0.15
        self.minimumMovingSpeed = minimumMovingSpeed.isFinite ? max(minimumMovingSpeed, 0) : 0.5
        self.maximumRecoverySeconds = maximumRecoverySeconds.isFinite ? max(maximumRecoverySeconds, 0) : 30
    }

    /// The bouts of `activity` joined into sets by recoveries of at most ``maximumRecoverySeconds``, in time order.
    ///
    /// Bouts shorter than ``minimumBoutSeconds`` are not found, so 8 s sprints with minutes of rest between them are never
    /// a set: they are an easy day, as the athlete decided (2026-12-18), while 10 × 20 s with 20 s rest is one hard effort.
    ///
    /// - Parameters:
    ///   - activity: The run.
    ///   - gradeModel: The grade-cost curve its speed is judged on (IOS-189): the athlete's own in effect on the run's day, or
    ///     the standard one.
    public func sets(in activity: Activity, gradeModel: some GradeCostModel = StandardGradeCostModel()) -> [PaceBoutSet] {
        var sets: [PaceBoutSet] = []
        for bout in bouts(in: activity, gradeModel: gradeModel) {
            if let last = sets.last, bout.start - last.end <= maximumRecoverySeconds {
                sets[sets.count - 1] = PaceBoutSet(start: last.start, end: bout.end, boutCount: last.boutCount + 1)
            } else {
                sets.append(PaceBoutSet(start: bout.start, end: bout.end, boutCount: 1))
            }
        }
        return sets
    }

    /// The bouts of `activity`, in time order; empty for anything but a run with a usable speed stream, or a run too short
    /// or too even to have any.
    ///
    /// - Parameters:
    ///   - activity: The run.
    ///   - gradeModel: The grade-cost curve its speed is judged on (IOS-189); see ``sets(in:gradeModel:)``.
    public func bouts(in activity: Activity, gradeModel: some GradeCostModel = StandardGradeCostModel()) -> [PaceBout] {
        guard activity.sport == .running else { return [] }
        let track = ElapsedDistanceTrack(speed: activity.speed, start: activity.start)
        guard let first = track.elapsed.first, let last = track.elapsed.last else { return [] }
        let gradeAdjusted = GradeAdjustedPace(activity: activity, model: gradeModel)
        let half = smoothingSeconds / 2

        // The smoothed speed at each grid point whose whole window lies inside the track; nil where the athlete stood still.
        var times: [TimeInterval] = []
        var speeds: [Double?] = []
        var time = first + half
        while time + half <= last {
            let flat = gradeAdjusted?.equivalentFlatMeters(from: time - half, to: time + half)
                ?? ((track.meters(atElapsed: time + half) ?? 0) - (track.meters(atElapsed: time - half) ?? 0))
            let speed = flat / smoothingSeconds
            times.append(time)
            speeds.append(speed >= minimumMovingSpeed ? speed : nil)
            time += Self.gridSeconds
        }
        let moving = speeds.compactMap { $0 }.sorted()
        guard moving.count >= 2, Double(moving.count) * Self.gridSeconds >= 2 * minimumBoutSeconds else { return [] }
        let baseline = moving[min(Int(Double(moving.count) * baselinePercentile), moving.count - 1)]
        let threshold = baseline * (1 + minimumSpeedGain)

        var bouts: [PaceBout] = []
        var index = 0
        while index < speeds.count {
            guard let speed = speeds[index], speed >= threshold else {
                index += 1
                continue
            }
            var end = index
            var total = 0.0
            while end < speeds.count, let value = speeds[end], value >= threshold {
                total += value
                end += 1
            }
            // The points are the middles of windows, so the bout runs from half a grid step before its first to half a
            // step after its last, which makes n points last n steps.
            let start = times[index] - Self.gridSeconds / 2
            let finish = times[end - 1] + Self.gridSeconds / 2
            // Smoothing widens a stretch by about half its window, which would make an 8 s sprint look 18 s long.
            if finish - start - smoothingSeconds / 2 >= minimumBoutSeconds {
                bouts.append(PaceBout(start: start, end: finish, speed: total / Double(end - index)))
            }
            index = end
        }
        return bouts
    }
}
