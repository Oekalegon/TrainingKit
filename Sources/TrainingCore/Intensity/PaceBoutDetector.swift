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

/// Finds the bouts of a run: the fast stretches of an interval session, a fartlek, a fast finish (IOS-183, phase 4 of
/// ``PerformedIntensityClassifier``, "pace as structure evidence").
///
/// Heart rate lags effort by half a minute or more, so it blurs short reps; speed answers at once and says *where* the
/// structure is. Raw pace misleads on hills (a hill rep is slow, the descent after it fast), so a bout is judged on the
/// **grade-adjusted** speed (``GradeAdjustedPace``): the speed the same effort would give on flat ground. A run without
/// altitude is judged on its plain speed.
///
/// A bout is a stretch of at least ``minimumBoutSeconds`` whose speed, smoothed over ``smoothingSeconds``, is at least
/// ``minimumSpeedGain`` faster than the run's *easy baseline*, the ``baselinePercentile`` of the run's moving speeds. The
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
    /// Slower than this, in metres per second, is standing or walking to a stop, not running.
    public var minimumMovingSpeed: Double

    /// The spacing of the speed grid, in seconds.
    static let gridSeconds: TimeInterval = 5

    /// Creates a detector; the defaults are starting values to tune against real runs.
    public init(
        smoothingSeconds: TimeInterval = 30, minimumBoutSeconds: TimeInterval = 30,
        baselinePercentile: Double = 0.35, minimumSpeedGain: Double = 0.15, minimumMovingSpeed: Double = 0.5
    ) {
        self.smoothingSeconds = smoothingSeconds.isFinite ? max(smoothingSeconds, Self.gridSeconds) : 30
        self.minimumBoutSeconds = minimumBoutSeconds.isFinite ? max(minimumBoutSeconds, Self.gridSeconds) : 30
        self.baselinePercentile = baselinePercentile.isFinite ? min(max(baselinePercentile, 0), 1) : 0.35
        self.minimumSpeedGain = minimumSpeedGain.isFinite ? max(minimumSpeedGain, 0) : 0.15
        self.minimumMovingSpeed = minimumMovingSpeed.isFinite ? max(minimumMovingSpeed, 0) : 0.5
    }

    /// The bouts of `activity`, in time order; empty for anything but a run with a usable speed stream, or a run too short
    /// or too even to have any.
    public func bouts(in activity: Activity) -> [PaceBout] {
        guard activity.sport == .running else { return [] }
        let track = ElapsedDistanceTrack(speed: activity.speed, start: activity.start)
        guard let first = track.elapsed.first, let last = track.elapsed.last else { return [] }
        let gradeAdjusted = GradeAdjustedPace(activity: activity)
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
            if finish - start >= minimumBoutSeconds {
                bouts.append(PaceBout(start: start, end: finish, speed: total / Double(end - index)))
            }
            index = end
        }
        return bouts
    }
}
