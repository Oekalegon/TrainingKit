import Foundation

/// The estimates on one day of the weekly series (IOS-187).
public struct WeeklyPowerThreshold: Sendable, Codable, Hashable {
    /// The day the estimates were worked out for.
    public let date: Date
    /// The estimates on that day and which one counts.
    public let estimation: PowerThresholdEstimation

    /// Creates a point of the series.
    public init(date: Date, estimation: PowerThresholdEstimation) {
        self.date = date
        self.estimation = estimation
    }
}

extension PowerThresholdEstimator {
    /// How many days apart the points of the weekly series are.
    public static let seriesIntervalDays = 7
    /// How far, as a fraction, the chosen estimate must lie from the threshold in effect to change it.
    public static let updateChange = 0.03
    /// How many weekly estimates in a row must show that change.
    public static let updateWeeks = 2
    /// A threshold that took effect within this many days isn't replaced, so a figure the athlete just typed in
    /// (or an update just made) gets time to prove itself.
    public static let updateQuietDays = 14

    /// The weekly series of estimates, oldest first: one every ``seriesIntervalDays`` days, the last on `date`.
    ///
    /// Each point looks back over its own windows, so the series shows how the estimate followed the athlete's
    /// fitness.
    ///
    /// - Parameters:
    ///   - activities: Every activity.
    ///   - athlete: The athlete.
    ///   - sport: The sport.
    ///   - source: The kind of device the power came from.
    ///   - date: The day of the last point.
    ///   - weeks: How many points to work out, at least one.
    public func weeklySeries(
        activities: [Activity], athlete: AthleteProfile, sport: Sport, source: PowerSource, through date: Date,
        weeks: Int
    ) -> [WeeklyPowerThreshold] {
        (0..<max(weeks, 1)).reversed().map { back in
            let day = date.addingTimeInterval(-Double(back * Self.seriesIntervalDays) * 86_400)
            return WeeklyPowerThreshold(
                date: day,
                estimation: estimate(activities: activities, athlete: athlete, sport: sport, source: source, asOf: day))
        }
    }

    /// The threshold the athlete's history should gain on `date`, or `nil` when it should stay as it is (IOS-187).
    ///
    /// A new ``ThresholdPowerSource/estimate`` entry is due when the last ``updateWeeks`` weekly estimates all have
    /// a good chosen estimate, all lie more than ``updateChange`` from the threshold in effect (all above it or all
    /// below it), and the threshold in effect:
    /// - isn't a test less than ``ThresholdPowerSource/testFreshness`` old, which an estimate must not replace;
    /// - didn't take effect in the last ``updateQuietDays`` days.
    ///
    /// With no threshold in effect at all, the first one is written once the estimates agree with each other within
    /// ``updateChange``, so the zones appear by themselves. The value is the mean of those estimates.
    ///
    /// - Parameters:
    ///   - series: The weekly series for the sport and source, as from ``weeklySeries(activities:athlete:sport:source:through:weeks:)``.
    ///   - athlete: The athlete, for the threshold in effect.
    ///   - sport: The sport.
    ///   - source: The kind of device the power came from.
    public func dueThreshold(
        from series: [WeeklyPowerThreshold], athlete: AthleteProfile, sport: Sport, source: PowerSource
    ) -> PowerThresholdSettings? {
        guard PowerZoneScheme.scheme(for: sport) != nil, series.count >= Self.updateWeeks,
            let today = series.last?.date
        else { return nil }
        let recent = series.suffix(Self.updateWeeks)
        let chosen = recent.compactMap { point -> Double? in
            guard let estimate = point.estimation.chosen, estimate.confidence == .good else { return nil }
            return estimate.watts
        }
        guard chosen.count == Self.updateWeeks else { return nil }
        let mean = chosen.reduce(0, +) / Double(chosen.count)
        let entries = athlete.powerThresholdHistory.filter { $0.sport == sport && $0.powerSource == source }
        if let current = athlete.powerThreshold(for: sport, source: source, asOf: today) {
            if case .test(let measuredOn) = current.source,
                today.timeIntervalSince(measuredOn) <= ThresholdPowerSource.testFreshness
            { return nil }
            if today.timeIntervalSince(current.effectiveDate) < Double(Self.updateQuietDays) * 86_400 { return nil }
            let change = chosen.map { ($0 - current.thresholdWatts) / current.thresholdWatts }
            guard change.allSatisfy({ $0 > Self.updateChange }) || change.allSatisfy({ $0 < -Self.updateChange })
            else { return nil }
        } else {
            guard entries.isEmpty, let low = chosen.min(), let high = chosen.max(),
                (high - low) <= Self.updateChange * mean
            else { return nil }
        }
        return PowerThresholdSettings(
            effectiveDate: today, sport: sport, powerSource: source, thresholdWatts: mean, source: .estimate)
    }
}

extension AthleteProfile {
    /// This athlete with a threshold power written for `sport` and `source` if the estimates call for one (IOS-187),
    /// otherwise unchanged.
    ///
    /// - Parameters:
    ///   - activities: Every activity.
    ///   - sport: The sport.
    ///   - source: The kind of device the power came from.
    ///   - date: The day to estimate for.
    ///   - estimator: The estimator, for tests that want other limits.
    public func updatingEstimatedPowerThreshold(
        activities: [Activity], sport: Sport, source: PowerSource, asOf date: Date,
        estimator: PowerThresholdEstimator = PowerThresholdEstimator()
    ) -> AthleteProfile {
        let series = estimator.weeklySeries(
            activities: activities, athlete: self, sport: sport, source: source, through: date,
            weeks: PowerThresholdEstimator.updateWeeks)
        guard let due = estimator.dueThreshold(from: series, athlete: self, sport: sport, source: source) else {
            return self
        }
        return recordingPowerThreshold(due)
    }
}
