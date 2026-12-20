import Foundation

/// How an estimate of the threshold power was made (IOS-186).
public enum PowerThresholdMethod: String, Sendable, Codable, Hashable, CaseIterable {
    /// The power at the lactate threshold heart rate, read off a line of power against heart rate through the
    /// recent steady stretches.
    case heartRate
    /// The usual watts per metre a second on flat ground, times the threshold speed (running only).
    case powerPerSpeed
    /// The critical power fitted to the best mean powers of the last 90 days.
    case criticalPower
}

/// How far an estimate can be trusted.
public enum PowerThresholdConfidence: String, Sendable, Codable, Hashable {
    /// Made from enough data, within reach of what was measured.
    case good
    /// Made, but stretched: the heart rates measured stay well below the threshold heart rate.
    case uncertain
    /// Only a floor: the efforts were not maximal, so the threshold is at least this.
    case lowerBound
}

/// One estimate of the threshold power, with what it was made from.
public struct PowerThresholdEstimate: Sendable, Codable, Hashable {
    /// How it was made.
    public let method: PowerThresholdMethod
    /// The threshold power in watts.
    public let watts: Double
    /// How far it can be trusted.
    public let confidence: PowerThresholdConfidence
    /// The steady stretches (``PowerThresholdMethod/heartRate``, ``PowerThresholdMethod/powerPerSpeed``) or the best
    /// efforts (``PowerThresholdMethod/criticalPower``) it was made from.
    public let inputCount: Int
    /// The activities those came from.
    public let activityCount: Int
    /// The lowest and highest heart rate among the stretches, for the heart-rate estimate, so the app can say "from
    /// 23 steady stretches in 9 runs, 128–162 bpm".
    public let heartRateRange: ClosedRange<Double>?

    /// Creates an estimate.
    public init(
        method: PowerThresholdMethod, watts: Double, confidence: PowerThresholdConfidence, inputCount: Int,
        activityCount: Int, heartRateRange: ClosedRange<Double>? = nil
    ) {
        self.method = method
        self.watts = watts
        self.confidence = confidence
        self.inputCount = inputCount
        self.activityCount = activityCount
        self.heartRateRange = heartRateRange
    }
}

/// The estimates for a sport and power source on one day, and which one counts (IOS-186).
public struct PowerThresholdEstimation: Sendable, Codable, Hashable {
    /// The power at threshold heart rate, or `nil` without enough stretches or a threshold heart rate.
    public let heartRate: PowerThresholdEstimate?
    /// Watts per metre a second times the threshold speed; `nil` unless running with enough flat stretches.
    public let powerPerSpeed: PowerThresholdEstimate?
    /// The critical power, or only a lower bound (``PowerThresholdConfidence/lowerBound``) when fewer than two
    /// efforts were maximal; `nil` without efforts.
    public let criticalPower: PowerThresholdEstimate?
    /// The estimate that counts, or `nil` when none is good enough to.
    public let chosen: PowerThresholdEstimate?
    /// Whether the power-per-speed estimate lies more than 8 % from the chosen one, which points at an out of date
    /// threshold heart rate or pace, so the athlete is shown both.
    public let disagree: Bool
    /// The power, in watts, the heart-rate line gives at the top of heart-rate zone 2 (IOS-188): the aerobic fitness
    /// line. It rises as easy running gets more economical, even in a base phase with no hard sessions. `nil` without
    /// a heart-rate line or heart-rate zones, or when the line wasn't made from heart rates reaching that far.
    public let aerobicWatts: Double?
    /// The median watts per metre a second on flat stretches (IOS-188): the running economy line. It should stay
    /// fairly flat, so a change points at a new watch, new shoes or a change in body weight rather than fitness.
    /// `nil` unless running with enough flat stretches.
    public let wattsPerMeterPerSecond: Double?
    /// The speed, in metres per second, a line of speed against heart rate through the flat running stretches gives at
    /// the top of heart-rate zone 2: how fast the athlete runs at a fixed, easy effort. It rises with aerobic fitness
    /// whatever the body mass or the watch, unlike the watts, which Apple works out from the pace and the mass. `nil`
    /// unless running with a line reaching near that heart rate.
    public let aerobicSpeed: Double?

    /// Creates an estimation.
    public init(
        heartRate: PowerThresholdEstimate?, powerPerSpeed: PowerThresholdEstimate?,
        criticalPower: PowerThresholdEstimate?, chosen: PowerThresholdEstimate?, disagree: Bool,
        aerobicWatts: Double? = nil, wattsPerMeterPerSecond: Double? = nil, aerobicSpeed: Double? = nil
    ) {
        self.heartRate = heartRate
        self.powerPerSpeed = powerPerSpeed
        self.criticalPower = criticalPower
        self.chosen = chosen
        self.disagree = disagree
        self.aerobicWatts = aerobicWatts
        self.wattsPerMeterPerSecond = wattsPerMeterPerSecond
        self.aerobicSpeed = aerobicSpeed
    }
}

/// Estimates the threshold power from an athlete's own activities (IOS-186; `docs/design/power-zones.md`).
///
/// It reads the ``PowerEfforts`` each activity stores (IOS-185), so it does no per-sample work. Every number here
/// is a starting value of ours, tried only on made-up activities.
public struct PowerThresholdEstimator: Sendable {
    /// How far back the heart-rate and power-per-speed estimates look, in days: 6 weeks.
    public static let steadyWindowDays = 42
    /// How far back the critical power looks, in days.
    public static let criticalPowerWindowDays = 90
    /// Efforts newer than this many days count in full; older ones count less and less.
    public static let fullWeightDays = 30
    /// What an effort at the far end of the critical-power window counts for.
    public static let oldestEffortWeight = 0.95
    /// The steepest ground, as a fraction, a running stretch may be on for the power to count as flat.
    public static let flatGrade = 0.02
    /// The fewest stretches a heart-rate line is fitted through.
    public static let minimumHeartRateStretches = 5
    /// The least spread of heart rate, in bpm, the stretches need for a line to be meaningful.
    public static let minimumHeartRateSpread = 8.0
    /// How far below the threshold heart rate the highest stretch may stay before the line is called stretched.
    public static let reachBPM = 10.0
    /// The fewest stretches the power per speed is taken from.
    public static let minimumSpeedStretches = 3
    /// The durations the critical power is fitted over, in seconds: 3 to 30 minutes.
    public static let criticalPowerDurations: Set<TimeInterval> = [180, 300, 600, 1_200, 1_800]
    /// The longest maximal effort the critical power needs, in seconds: fitted through short efforts alone it would
    /// come out far too high, so one of 10 minutes or more must be among them.
    public static let minimumLongestEffort: TimeInterval = 600
    /// How far apart, as a fraction, the power per speed and the chosen estimate may be before both are shown.
    public static let disagreement = 0.08

    /// Creates an estimator.
    public init() {}

    /// The estimates for `sport` and `source` on `date`.
    ///
    /// - Parameters:
    ///   - activities: Every activity; the ones of another sport or power source, outside the windows or without
    ///     efforts are left out.
    ///   - athlete: The athlete, for the threshold heart rate and pace in effect on `date`.
    ///   - sport: The sport.
    ///   - source: The kind of device the power came from; only power of this source is used.
    ///   - date: The day to estimate for.
    public func estimate(
        activities: [Activity], athlete: AthleteProfile, sport: Sport, source: PowerSource, asOf date: Date
    ) -> PowerThresholdEstimation {
        let usable = activities.filter {
            $0.sport == sport && $0.start <= date && $0.powerEfforts != nil
                && ($0.powerSource ?? Self.assumedSource(for: sport)) == source
        }
        let lthr = athlete.heartRateZoneSettings(asOf: date)?.lactateThresholdHeartRateBPM
        let fit = heartRateFit(usable, sport: sport, asOf: date)
        let heartRate = lthr.flatMap { fit?.estimate(atThreshold: $0) }
        let speed = sport == .running ? powerPerSpeed(usable, athlete: athlete, asOf: date) : nil
        let perSpeed = speed?.estimate
        let zone2Top = athlete.heartRateZoneModel(asOf: date)?.zoneBPMRange(2)?.upperBound
        let aerobic = zone2Top.flatMap { fit?.value(atAerobicTop: $0) }
        let aerobicSpeed = sport == .running
            ? zone2Top.flatMap { heartRateFit(usable, sport: sport, asOf: date, value: \.meanSpeed)?.value(atAerobicTop: $0) }
            : nil
        let critical = criticalPowerEstimate(usable, lthr: lthr, asOf: date)

        let chosen: PowerThresholdEstimate?
        if let critical, critical.confidence == .good {
            chosen = critical
        } else if let heartRate, heartRate.confidence == .good {
            chosen = heartRate
        } else if let perSpeed {
            chosen = perSpeed
        } else {
            chosen = heartRate
        }
        var disagree = false
        if let perSpeed, let chosen, chosen.method != .powerPerSpeed {
            disagree = abs(perSpeed.watts - chosen.watts) > Self.disagreement * chosen.watts
        }
        return PowerThresholdEstimation(
            heartRate: heartRate, powerPerSpeed: perSpeed, criticalPower: critical, chosen: chosen, disagree: disagree,
            aerobicWatts: aerobic, wattsPerMeterPerSecond: speed?.ratio, aerobicSpeed: aerobicSpeed)
    }

    /// What an activity's power counts as while its source isn't read: a ride's is a power meter's and anything else's
    /// the Watch's, as in ``PowerSource/unrecordedDefault``.
    private static func assumedSource(for sport: Sport) -> PowerSource {
        sport == .cycling ? .powerMeter : .unrecordedDefault
    }

    private static func days(from earlier: Date, to later: Date) -> Double {
        later.timeIntervalSince(earlier) / 86_400
    }

    /// A stretch's grade is flat enough for a runner's power to be read as flat-ground power: unknown grade (a
    /// treadmill, or no altitude) counts as flat.
    private static func isFlat(_ stretch: SteadyStretch, sport: Sport) -> Bool {
        sport != .running || abs(stretch.meanGrade ?? 0) <= flatGrade
    }

    /// The line of power against heart rate through the recent steady stretches.
    private struct HeartRateFit {
        let slope: Double
        let intercept: Double
        let low: Double
        let high: Double
        let inputCount: Int
        let activityCount: Int

        /// The estimate at the threshold heart rate `lthr`, or `nil` when it isn't a power.
        func estimate(atThreshold lthr: Double) -> PowerThresholdEstimate? {
            let watts = intercept + slope * lthr
            guard watts.isFinite, watts > 0 else { return nil }
            return PowerThresholdEstimate(
                method: .heartRate, watts: watts, confidence: high >= lthr - PowerThresholdEstimator.reachBPM ? .good : .uncertain,
                inputCount: inputCount, activityCount: activityCount, heartRateRange: low...high)
        }

        /// The line's value (watts, or metres per second for the speed line) at the top of heart-rate zone 2, or `nil` when the stretches don't reach near that heart rate (the
        /// line would be stretched past what was measured).
        func value(atAerobicTop bpm: Double) -> Double? {
            guard bpm >= low - PowerThresholdEstimator.reachBPM, bpm <= high else { return nil }
            let watts = intercept + slope * bpm
            return watts.isFinite && watts > 0 ? watts : nil
        }
    }

    /// The line of `value` (the power by default; the speed for the aerobic speed) against heart rate through the recent
    /// flat steady stretches; `watts` and `intercept` hold that value.
    private func heartRateFit(
        _ activities: [Activity], sport: Sport, asOf date: Date, value: KeyPath<SteadyStretch, Double?>? = nil
    ) -> HeartRateFit? {
        var points: [(heartRate: Double, watts: Double, weight: Double)] = []
        var contributing = Set<UUID>()
        for activity in activities where Self.days(from: activity.start, to: date) <= Double(Self.steadyWindowDays) {
            for stretch in activity.powerEfforts?.steadyStretches ?? [] where Self.isFlat(stretch, sport: sport) {
                guard let bpm = stretch.meanHeartRate, bpm > 0 else { continue }
                let reading: Double? = value.map { stretch[keyPath: $0] } ?? .some(stretch.meanWatts)
                guard let reading, reading > 0 else { continue }
                points.append((bpm, reading, stretch.duration))
                contributing.insert(activity.id)
            }
        }
        guard points.count >= Self.minimumHeartRateStretches,
            let low = points.map(\.heartRate).min(), let high = points.map(\.heartRate).max(),
            high - low >= Self.minimumHeartRateSpread,
            let line = Self.weightedLine(points.map { ($0.heartRate, $0.watts, $0.weight) }), line.slope > 0
        else { return nil }
        return HeartRateFit(
            slope: line.slope, intercept: line.intercept, low: low, high: high, inputCount: points.count,
            activityCount: contributing.count)
    }

    private func powerPerSpeed(
        _ activities: [Activity], athlete: AthleteProfile, asOf date: Date
    ) -> (estimate: PowerThresholdEstimate, ratio: Double)? {
        var ratios: [Double] = []
        var contributing = Set<UUID>()
        for activity in activities where Self.days(from: activity.start, to: date) <= Double(Self.steadyWindowDays) {
            for stretch in activity.powerEfforts?.steadyStretches ?? [] where Self.isFlat(stretch, sport: .running) {
                guard let speed = stretch.meanSpeed, speed > 0.5 else { continue }
                ratios.append(stretch.meanWatts / speed)
                contributing.insert(activity.id)
            }
        }
        let pace = athlete.paceModel(asOf: date).thresholdPaceSecondsPerKilometer
        guard ratios.count >= Self.minimumSpeedStretches, pace.isFinite, pace > 0 else { return nil }
        let sorted = ratios.sorted()
        let middle = sorted.count / 2
        let median = sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
        let estimate = PowerThresholdEstimate(
            method: .powerPerSpeed, watts: median * (1_000 / pace), confidence: .good, inputCount: ratios.count,
            activityCount: contributing.count)
        return (estimate, median)
    }

    private func criticalPowerEstimate(
        _ activities: [Activity], lthr: Double?, asOf date: Date
    ) -> PowerThresholdEstimate? {
        // Per duration, the best weighted mean power among the maximal efforts, and the best long effort of all, for the lower bound.
        var maximal: [TimeInterval: (watts: Double, activity: UUID)] = [:]
        var lowest: (watts: Double, duration: TimeInterval)?
        var contributing = Set<UUID>()
        for activity in activities {
            let age = Self.days(from: activity.start, to: date)
            guard age <= Double(Self.criticalPowerWindowDays) else { continue }
            let span = Double(Self.criticalPowerWindowDays - Self.fullWeightDays)
            let weight = age <= Double(Self.fullWeightDays)
                ? 1 : 1 - (1 - Self.oldestEffortWeight) * (age - Double(Self.fullWeightDays)) / span
            for effort in activity.powerEfforts?.bestMeanPowers ?? []
            where Self.criticalPowerDurations.contains(effort.durationSeconds) {
                let watts = effort.watts * weight
                if effort.durationSeconds >= 1_200, watts > (lowest?.watts ?? 0) || lowest == nil {
                    lowest = (watts, effort.durationSeconds)
                }
                if let lthr, let end = effort.endHeartRate, end >= lthr, watts > (maximal[effort.durationSeconds]?.watts ?? 0) {
                    maximal[effort.durationSeconds] = (watts, activity.id)
                }
            }
        }
        for entry in maximal.values { contributing.insert(entry.activity) }
        if maximal.count >= 2, let longest = maximal.keys.max(), longest >= Self.minimumLongestEffort,
            let line = Self.weightedLine(maximal.map { ($0.key, $0.value.watts * $0.key, 1.0) }),
            line.slope > 0, line.intercept >= 0,
            let shortest = maximal.keys.min(), let shortestWatts = maximal[shortest]?.watts, line.slope < shortestWatts
        {
            // Work = CP × time + W′, so the slope of work against time is the critical power.
            return PowerThresholdEstimate(
                method: .criticalPower, watts: line.slope, confidence: .good, inputCount: maximal.count,
                activityCount: contributing.count)
        }
        guard let lowest else { return nil }
        return PowerThresholdEstimate(
            method: .criticalPower, watts: lowest.watts, confidence: .lowerBound, inputCount: 1, activityCount: 1)
    }

    /// The least-squares line `y = intercept + slope × x` through points, each weighted, or `nil` when `x` doesn't
    /// vary.
    private static func weightedLine(_ points: [(x: Double, y: Double, weight: Double)]) -> (slope: Double, intercept: Double)? {
        let total = points.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return nil }
        let meanX = points.reduce(0) { $0 + $1.weight * $1.x } / total
        let meanY = points.reduce(0) { $0 + $1.weight * $1.y } / total
        let variance = points.reduce(0) { $0 + $1.weight * ($1.x - meanX) * ($1.x - meanX) }
        guard variance > 0 else { return nil }
        let covariance = points.reduce(0) { $0 + $1.weight * ($1.x - meanX) * ($1.y - meanY) }
        let slope = covariance / variance
        return (slope, meanY - slope * meanX)
    }
}
