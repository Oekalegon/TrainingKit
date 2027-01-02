import Foundation

/// Computes descriptive statistics from activities, plans, and workouts — pure functions,
/// computed on demand rather than persisted, that share the athlete's activities and zone model
/// with the load pipeline but never feed CTL/ATL.
///
/// A future week is projected from ``PlannedActivity``/``StructuredWorkout`` the same way
/// ``DailyLoadSeries`` projects future days: `today`'s activities win if any exist, otherwise the
/// plan's estimate is used, and every day after `today` is planned-only — an actual ``Activity``
/// dated after `today` is excluded, not just an unmatched plan, so replaying "as of a past date"
/// against a store that already has later data agrees with what ``DailyLoadSeries`` would show.
public struct StatisticsCalculator: Sendable {
    /// Tried in order per activity; the first to succeed wins.
    public var calculators: [any LoadCalculator]
    /// Estimates load for a planned activity's workout.
    public var estimator: any PlannedLoadEstimator
    /// Turns a workout step's `StepGoal` into a duration, for projecting planned distance/time.
    public var durationEstimator: WorkoutDurationEstimator
    /// Gaps between consecutive heart-rate samples longer than this are excluded from time in zone.
    public var gapThresholdSeconds: TimeInterval
    /// The planned workouts that are run on a course, by plan id (APP-35): ``periodStats`` and ``periodStatsSplit``
    /// count these by what they come to on it instead of by their steps alone. Empty by default.
    public var courseEstimates: [UUID: CourseEstimate] = [:]

    /// Creates a statistics calculator.
    ///
    /// - Parameters:
    ///   - calculators: Tried in order per activity; defaults to an ``ExponentialTRIMPCalculator``
    ///     constructed with the same `gapThresholdSeconds` given here, followed by
    ///     ``DurationRPECalculator``. Passing a custom array is the caller's own choice to decouple
    ///     the two; the default deliberately can't drift out of sync with `gapThresholdSeconds`, so
    ///     that an activity's `load` and its `timeInZone` (below) always agree on which segments
    ///     count as "in the activity".
    ///   - estimator: Estimates load for planned activities; defaults to ``TRIMPPlanEstimator``.
    ///   - durationEstimator: Turns a workout step's goal into a duration; defaults to a plain
    ///     ``WorkoutDurationEstimator``.
    ///   - gapThresholdSeconds: Gaps longer than this are excluded from time in zone (and from the
    ///     default `calculators`' TRIMP integration); defaults to 60.
    public init(
        calculators: [any LoadCalculator]? = nil,
        estimator: any PlannedLoadEstimator = TRIMPPlanEstimator(),
        durationEstimator: WorkoutDurationEstimator = WorkoutDurationEstimator(),
        gapThresholdSeconds: TimeInterval = 60
    ) {
        self.calculators = calculators ?? [
            ExponentialTRIMPCalculator(gapThresholdSeconds: gapThresholdSeconds),
            ImportedLoadCalculator(),
            DurationRPECalculator(),
        ]
        self.estimator = estimator
        self.durationEstimator = durationEstimator
        self.gapThresholdSeconds = gapThresholdSeconds
    }

    // MARK: - Per activity

    /// Summarizes one completed activity: distance/time/average heart rate, time in zone, and load.
    ///
    /// - Parameters:
    ///   - activity: The activity to summarize.
    ///   - athlete: Supplies the heart-rate zone settings effective on `activity.start` and is
    ///     passed through to `calculators`.
    public func summary(for activity: Activity, athlete: AthleteProfile) -> ActivitySummary {
        Logging.statistics.debug(
            "summary(for:athlete:) activity \(activity.id, privacy: .public) dated \(activity.start, privacy: .public) has \(activity.heartRate.count, privacy: .public) heart-rate samples"
        )
        let load = firstSuccessfulLoad(for: activity, athlete: athlete)
        if load == nil {
            Logging.statistics.warning("summary(for:athlete:) found no successful calculator for activity \(activity.id, privacy: .public); reporting a zero-confidence 0")
        }
        // `.exponentialTRIMP` is picked arbitrarily here — neither method fits "no calculator could
        // score this at all" (LoadMethod has no dedicated case for it). `confidence == 0` is the
        // actual signal; a caller must check it rather than trusting `.method` alone in this case.
        return ActivitySummary(
            activityID: activity.id,
            sport: activity.sport,
            distanceMeters: activity.distanceMeters,
            movingTime: activity.duration,
            averageHeartRateBPM: averageHeartRate(activity.heartRate),
            timeInZone: timeInZone(for: activity, athlete: athlete),
            load: load ?? TrainingLoad(value: 0, method: .exponentialTRIMP, confidence: 0)
        )
    }

    // MARK: - Per week

    /// Computes one ``WeeklyStats`` per calendar week from the earliest activity/plan (or `today`,
    /// whichever is earlier) through `today` (or the latest activity/plan, whichever is later).
    ///
    /// Week boundaries follow ``AthleteProfile/weekStartsOn`` in ``AthleteProfile/timeZone``.
    ///
    /// - Parameters:
    ///   - activities: Completed activities to summarize with `calculators`.
    ///   - plans: Planned activities to project with `estimator`/`durationEstimator` for weeks that
    ///     aren't fully in the past.
    ///   - workouts: The library workouts `plans` reference, looked up by id.
    ///   - races: Races to project like planned activities from `today` on, with their distance, their
    ///     time (the goal time, or the time at the athlete's pace model), their load (``Race/expectedLoadOverride``
    ///     or an estimate, as ``DailyLoadSeries`` adds it) and their time in zone (MVP5-149); defaults to none.
    ///     A plan on the race day is counted as well, as in the series. Pass the races that matter for the
    ///     weeks shown: a race far ahead adds the empty weeks up to it.
    ///   - athlete: Supplies the timezone, week-start day, and zone settings used throughout.
    ///   - today: The boundary between "actual" and "estimated" days; injected rather than
    ///     `Date()` so the result is deterministic.
    /// - Returns: One ``WeeklyStats`` per calendar week, oldest first, with no gaps.
    public func weeklyStats(
        activities: [Activity],
        plans: [PlannedActivity],
        workouts: [StructuredWorkout],
        races: [Race] = [],
        athlete: AthleteProfile,
        asOf today: Date
    ) -> [WeeklyStats] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = athlete.timeZone
        calendar.firstWeekday = athlete.weekStartsOn.rawValue

        let allDays = activities.map(\.start) + plans.map(\.date) + races.map(\.date).filter { calendar.startOfDay(for: $0) >= calendar.startOfDay(for: today) } + [today]
        guard let firstDay = allDays.min(), let lastDay = allDays.max() else { return [] }

        let firstWeekStart = weekStart(containing: firstDay, calendar: calendar)
        let lastWeekStart = weekStart(containing: lastDay, calendar: calendar)

        var result: [WeeklyStats] = []
        var previous: PeriodStats?
        var weekStartDate = firstWeekStart
        while weekStartDate <= lastWeekStart {
            let weekEnd = calendar.date(byAdding: .day, value: 6, to: weekStartDate)!
            let period = periodStats(
                activities: activities,
                plans: plans,
                workouts: workouts,
                races: races,
                athlete: athlete,
                range: weekStartDate...weekEnd,
                asOf: today,
                previous: previous
            )
            result.append(WeeklyStats(weekStart: weekStartDate, period: period))
            previous = period
            weekStartDate = calendar.date(byAdding: .day, value: 7, to: weekStartDate)!
        }
        return result
    }

    // MARK: - Per period

    /// Computes descriptive totals over an arbitrary calendar-day `range`.
    ///
    /// - Parameters:
    ///   - activities: Completed activities to summarize with `calculators`.
    ///   - plans: Planned activities to project with `estimator`/`durationEstimator` for days in
    ///     `range` that aren't in the past.
    ///   - workouts: The library workouts `plans` reference, looked up by id.
    ///   - races: Races to project like planned activities, on the same rule as plans: on `today` only if
    ///     nothing was completed that day, and on days after it (MVP5-149); defaults to none.
    ///   - athlete: Supplies the timezone and zone settings used throughout.
    ///   - range: The calendar-day range to summarize, in the athlete's timezone. Both bounds are
    ///     inclusive whole days.
    ///   - today: The boundary between "actual" and "estimated" days, matching ``DailyLoadSeries``.
    ///   - previous: The immediately preceding period of the same length, to compute `delta`
    ///     against; `nil` if there isn't one (e.g. the first week in a series).
    ///   - paceHistory: Earlier activities to forecast the plans' distance and duration from (see
    ///     ``projection(for:athlete:paceHistory:before:excluding:)``); empty for the pace model alone.
    public func periodStats(
        activities: [Activity],
        plans: [PlannedActivity],
        workouts: [StructuredWorkout],
        races: [Race] = [],
        athlete: AthleteProfile,
        range: ClosedRange<Date>,
        asOf today: Date,
        previous: PeriodStats?,
        paceHistory: PaceHistory = .empty
    ) -> PeriodStats {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = athlete.timeZone
        let todayStart = calendar.startOfDay(for: today)
        let rangeStart = calendar.startOfDay(for: range.lowerBound)
        let rangeEnd = calendar.startOfDay(for: range.upperBound)
        let workoutsByID = Dictionary(uniqueKeysWithValues: workouts.map { ($0.id, $0) })

        // Mirrors DailyLoadSeries's merge rule exactly: a day after today is planned-only, so an
        // actual activity dated after `today` (e.g. replaying "as of last Tuesday" against data
        // that already includes what happened since) is excluded here just as DailyLoadSeries
        // ignores it for CTL/ATL, rather than this descriptive view silently disagreeing with the
        // fitness series about what "today" means for the same data.
        let activitiesInRange = activities.filter { activity in
            let day = calendar.startOfDay(for: activity.start)
            return day >= rangeStart && day <= rangeEnd && day <= todayStart
        }
        let daysWithActivity = Set(activitiesInRange.map { calendar.startOfDay(for: $0.start) })

        // Mirrors DailyLoadSeries's merge rule: a plan only contributes on today (if nothing
        // actual happened that day) or on a day after today.
        let plansInRange = plans.filter { plan in
            let day = calendar.startOfDay(for: plan.date)
            guard day >= rangeStart && day <= rangeEnd else { return false }
            if day < todayStart { return false }
            if day == todayStart { return !daysWithActivity.contains(day) }
            return true
        }
        // A race counts like a plan, as in ``DailyLoadSeries``.
        let racesInRange = races.filter { race in
            let day = calendar.startOfDay(for: race.date)
            guard day >= rangeStart && day <= rangeEnd && day >= todayStart else { return false }
            return day != todayStart || !daysWithActivity.contains(day)
        }

        var itemsBySport: [Sport: [StatItem]] = [:]
        for (sport, item) in activityItems(activitiesInRange, athlete: athlete) {
            itemsBySport[sport, default: []].append(item)
        }
        for (sport, item) in plannedItems(plansInRange, workoutsByID: workoutsByID, athlete: athlete, paceHistory: paceHistory) {
            itemsBySport[sport, default: []].append(item)
        }
        for (sport, item) in raceItems(racesInRange, athlete: athlete) {
            itemsBySport[sport, default: []].append(item)
        }

        let isProjected = rangeEnd > todayStart || (rangeEnd == todayStart && !(plansInRange.isEmpty && racesInRange.isEmpty))

        let bySport = bySport(itemsBySport)

        let allItems = itemsBySport.values.flatMap { $0 }
        // Each is its own maximum: the longest by time is not necessarily the furthest.
        let longestTime = allItems.map(\.time).max() ?? 0
        let longestDistance = allItems.compactMap(\.distanceMeters).max()

        let current = PeriodStats(
            range: range,
            isProjected: isProjected,
            bySport: bySport,
            totalDistanceMeters: allItems.reduce(0) { $0 + ($1.distanceMeters ?? 0) },
            totalTime: allItems.reduce(0) { $0 + $1.time },
            totalLoad: allItems.reduce(0) { $0 + $1.load },
            timeInZone: allItems.reduce(TimeInZone()) { $0 + $1.timeInZone },
            activityCount: allItems.count,
            longestActivityTime: longestTime,
            longestActivityDistanceMeters: longestDistance,
            delta: nil
        )

        guard let previous else { return current }
        return PeriodStats(
            range: current.range,
            isProjected: current.isProjected,
            bySport: current.bySport,
            totalDistanceMeters: current.totalDistanceMeters,
            totalTime: current.totalTime,
            totalLoad: current.totalLoad,
            timeInZone: current.timeInZone,
            activityCount: current.activityCount,
            longestActivityTime: current.longestActivityTime,
            longestActivityDistanceMeters: current.longestActivityDistanceMeters,
            delta: PeriodDelta.delta(from: previous, to: current)
        )
    }

    /// Computes `range`'s performed and planned totals independently, per sport, rather than
    /// ``periodStats(activities:plans:workouts:races:athlete:range:asOf:previous:paceHistory:)``'s single merged
    /// figure.
    ///
    /// `periodStats` follows the same either/or rule ``DailyLoadSeries`` uses for CTL/ATL: a plan
    /// only contributes on a day that has no completed activity of its own. That's right for a
    /// single running total, but leaves no way to show "here's what was planned, and here's what
    /// actually happened" side by side for a day where both exist, or a still-open plan for today
    /// that hasn't been performed yet — the whole point of this method. `actual` sums every
    /// completed activity in `range` unconditionally; `planned` sums every ``PlannedActivity`` in
    /// `range` dated `today` or later that has not yet been matched to a completed activity
    /// (`completedActivityID == nil`) — a matched plan is already counted in `actual`. Neither side
    /// excludes a day just because the other has something for it. Beyond the stored link nothing
    /// here matches plans to activities, so an unmatched plan on a day that also has an activity
    /// still counts as planned. Callers should pass the activities for the whole `range`: a matched
    /// plan whose activity is not in `activities` appears on neither side.
    ///
    /// - Parameters:
    ///   - activities: Completed activities to summarize with `calculators`.
    ///   - plans: Planned activities to project with `estimator`/`durationEstimator`, restricted to
    ///     `today` or later and to those not yet matched to a completed activity
    ///     (`completedActivityID == nil`) — a matched plan is already counted as that activity.
    ///   - workouts: The library workouts `plans` reference, looked up by id.
    ///   - races: Races dated `today` or later, projected on the planned side like unmatched plans: a race
    ///     has no link to the activity that records it, so on its day it counts on both sides (MVP5-149);
    ///     defaults to none.
    ///   - athlete: Supplies the timezone and zone settings used throughout.
    ///   - range: The calendar-day range to summarize, in the athlete's timezone. Both bounds are
    ///     inclusive whole days.
    ///   - today: The boundary before which a plan is excluded (it's already past and unperformed,
    ///     so it reads as missed rather than as a bar this keeps showing indefinitely) — activities
    ///     dated after `today` are likewise excluded, matching `periodStats`'s own replay semantics.
    ///   - paceHistory: Earlier activities to forecast the plans' distance and duration from (see
    ///     ``projection(for:athlete:paceHistory:before:excluding:)``); empty for the pace model alone.
    public func periodStatsSplit(
        activities: [Activity],
        plans: [PlannedActivity],
        workouts: [StructuredWorkout],
        races: [Race] = [],
        athlete: AthleteProfile,
        range: ClosedRange<Date>,
        asOf today: Date,
        paceHistory: PaceHistory = .empty
    ) -> PeriodStatsSplit {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = athlete.timeZone
        let todayStart = calendar.startOfDay(for: today)
        let rangeStart = calendar.startOfDay(for: range.lowerBound)
        let rangeEnd = calendar.startOfDay(for: range.upperBound)
        let workoutsByID = Dictionary(uniqueKeysWithValues: workouts.map { ($0.id, $0) })

        let activitiesInRange = activities.filter { activity in
            let day = calendar.startOfDay(for: activity.start)
            return day >= rangeStart && day <= rangeEnd && day <= todayStart
        }
        let plansInRange = plans.filter { plan in
            guard plan.completedActivityID == nil else { return false }
            let day = calendar.startOfDay(for: plan.date)
            return day >= rangeStart && day <= rangeEnd && day >= todayStart
        }

        var actualBySport: [Sport: [StatItem]] = [:]
        for (sport, item) in activityItems(activitiesInRange, athlete: athlete) {
            actualBySport[sport, default: []].append(item)
        }
        var plannedBySport: [Sport: [StatItem]] = [:]
        for (sport, item) in plannedItems(plansInRange, workoutsByID: workoutsByID, athlete: athlete, paceHistory: paceHistory) {
            plannedBySport[sport, default: []].append(item)
        }
        let racesInRange = races.filter { race in
            let day = calendar.startOfDay(for: race.date)
            return day >= rangeStart && day <= rangeEnd && day >= todayStart
        }
        for (sport, item) in raceItems(racesInRange, athlete: athlete) {
            plannedBySport[sport, default: []].append(item)
        }

        return PeriodStatsSplit(actual: bySport(actualBySport), planned: bySport(plannedBySport))
    }

    // MARK: - Support

    /// One contributing activity or planned activity's totals, before grouping by sport.
    private struct StatItem {
        let distanceMeters: Double?
        let time: TimeInterval
        let load: Double
        let timeInZone: TimeInZone
    }

    /// `activities`, each turned into its own per-sport `StatItem` via `summary(for:athlete:)` —
    /// shared by `periodStats` and `periodStatsSplit`.
    private func activityItems(_ activities: [Activity], athlete: AthleteProfile) -> [(Sport, StatItem)] {
        activities.map { activity in
            let summary = summary(for: activity, athlete: athlete)
            let item = StatItem(
                distanceMeters: summary.distanceMeters,
                time: summary.movingTime,
                load: summary.load.value,
                timeInZone: summary.timeInZone
            )
            return (activity.sport, item)
        }
    }

    /// `plans`, each turned into its own per-sport `StatItem` via `project(workout:athlete:…)` /
    /// `estimator` — shared by `periodStats` and `periodStatsSplit`. A plan whose workout is no
    /// longer in `workoutsByID` (deleted from the library) is silently skipped, same as
    /// `periodStats` always has.
    private func plannedItems(
        _ plans: [PlannedActivity], workoutsByID: [UUID: StructuredWorkout], athlete: AthleteProfile,
        paceHistory: PaceHistory
    ) -> [(Sport, StatItem)] {
        plans.compactMap { plan in
            guard let workout = workoutsByID[plan.workoutID] else { return nil }
            let course = courseEstimates[plan.id]
            // On a course the workout as run there carries the times, and so the zones and the load.
            let run = course?.workout ?? workout
            let projection = project(workout: run, athlete: athlete, paceHistory: paceHistory, before: plan.date, excluding: nil)
            let load = plan.expectedLoadOverride ?? estimator.estimatedLoad(for: run, athlete: athlete).value
            let item = StatItem(
                distanceMeters: course?.distanceMeters ?? projection.distanceMeters,
                time: course?.duration ?? projection.duration,
                load: load,
                timeInZone: projection.timeInZone
            )
            return (workout.sport, item)
        }
    }

    /// `races`, each turned into a `StatItem` the way a planned activity is (MVP5-149): the race's own
    /// distance, the duration and time in zone of the one-step workout it stands for (``RaceLoad``), and
    /// its load. The pace history is not used: a race is not like the athlete's earlier workouts.
    private func raceItems(_ races: [Race], athlete: AthleteProfile) -> [(Sport, StatItem)] {
        races.map { race in
            let workout = RaceLoad.workout(for: race, athlete: athlete)
            let projection = project(workout: workout, athlete: athlete, paceHistory: .empty, before: race.date, excluding: nil)
            let item = StatItem(
                distanceMeters: race.distanceMeters,
                time: projection.duration,
                load: RaceLoad.load(for: race, estimator: estimator, athlete: athlete),
                timeInZone: projection.timeInZone
            )
            return (workout.sport, item)
        }
    }

    /// Sums each sport's own `StatItem`s into its `SportPeriodStats` — shared by `periodStats` and
    /// `periodStatsSplit`.
    private func bySport(_ itemsBySport: [Sport: [StatItem]]) -> [Sport: SportPeriodStats] {
        var result: [Sport: SportPeriodStats] = [:]
        for (sport, items) in itemsBySport {
            result[sport] = SportPeriodStats(
                sport: sport,
                distanceMeters: items.reduce(0) { $0 + ($1.distanceMeters ?? 0) },
                time: items.reduce(0) { $0 + $1.time },
                load: items.reduce(0) { $0 + $1.load },
                timeInZone: items.reduce(TimeInZone()) { $0 + $1.timeInZone },
                activityCount: items.count,
                longestActivityDistanceMeters: items.compactMap(\.distanceMeters).max()
            )
        }
        return result
    }

    /// An unweighted mean of every sample's bpm. This skews toward whichever effort level happens
    /// to be sampled more densely on an irregularly-sampled stream (unlike `load`/`timeInZone`,
    /// which are time-weighted via ``HeartRateSegmentIterator``) — acceptable here since this is a
    /// display-only descriptive stat that never feeds load, but worth revisiting if it starts
    /// informing anything load-adjacent.
    private func averageHeartRate(_ samples: [HeartRateSample]) -> Double? {
        guard !samples.isEmpty else { return nil }
        return samples.reduce(0) { $0 + $1.bpm } / Double(samples.count)
    }

    private func firstSuccessfulLoad(for activity: Activity, athlete: AthleteProfile) -> TrainingLoad? {
        var lastError: (any Error)?
        for calculator in calculators {
            do {
                return try calculator.load(for: activity, athlete: athlete)
            } catch {
                lastError = error
            }
        }
        if let lastError {
            Logging.statistics.debug(
                "No load calculator produced a value for activity \(activity.id, privacy: .public): \(String(describing: lastError), privacy: .public)"
            )
        }
        return nil
    }

    /// Integrates ``Activity/heartRate`` into per-zone seconds via ``TimeInZoneBuilder``, sharing
    /// segments and the gap rule with ``ExponentialTRIMPCalculator``.
    private func timeInZone(for activity: Activity, athlete: AthleteProfile) -> TimeInZone {
        TimeInZoneBuilder(gapThresholdSeconds: gapThresholdSeconds).timeInZone(for: activity, athlete: athlete)
    }

    /// The distance and duration a planned `workout` is expected to produce at `athlete`'s pace
    /// model alone — the same projection the weekly/period statistics use for a day that isn't done
    /// yet when they're given no ``PaceHistory``, so a per-workout figure shown in an app agrees with
    /// the totals it rolls into. With a history, use
    /// ``projection(for:athlete:paceHistory:before:excluding:)``.
    ///
    /// `.time`/`.open` steps are converted to distance through `athlete`'s pace model at the step's
    /// target zone (see ``PlannedWorkoutProjector``), so the distance of a duration-based workout is
    /// an estimate, not something the workout itself defines.
    ///
    /// - Parameters:
    ///   - workout: The planned workout.
    ///   - athlete: Supplies the heart-rate zone settings and pace model the projection uses.
    /// - Returns: The projected distance (`nil` when `athlete` has no current heart-rate zone
    ///   settings to derive step intensities from) and duration.
    public func projection(for workout: StructuredWorkout, athlete: AthleteProfile) -> WorkoutProjection {
        projection(for: workout, athlete: athlete, paceHistory: .empty, before: .distantFuture)
    }

    /// The distance and duration a planned `workout` is expected to produce, forecast from the
    /// athlete's earlier, similar workouts in `paceHistory` (MVP2-35, MVP2-111).
    ///
    /// Earlier workouts are matched on their time in each heart-rate zone, duration, recency and
    /// whether they ran the same workout or template. Each step then takes the pace that kind of step
    /// in that zone was run at, kept slower in lower zones than in higher ones, and an `.open` step
    /// the time it took before; see ``PaceHistory``. Without a similar earlier workout this is
    /// ``projection(for:athlete:)``.
    ///
    /// Pass the same `paceHistory` to ``periodStats(activities:plans:workouts:races:athlete:range:asOf:previous:paceHistory:)``
    /// and ``periodStatsSplit(activities:plans:workouts:races:athlete:range:asOf:paceHistory:)``, with the
    /// plan's date as `cutoff`, so a per-workout figure agrees with the totals it rolls into.
    ///
    /// - Parameters:
    ///   - workout: The planned workout.
    ///   - athlete: Supplies the heart-rate zone settings and the pace model the forecast starts from.
    ///   - paceHistory: Earlier activities to learn paces from.
    ///   - cutoff: Only activities that started before this are used, normally the plan's date, so
    ///     a plan's own activity can't inform what it expected.
    ///   - excludedActivityID: An activity to leave out, e.g. the one the plan is linked to.
    /// - Returns: The forecast distance (`nil` when `athlete` has no current heart-rate zone
    ///   settings) and duration, and how many earlier activities they came from.
    public func projection(
        for workout: StructuredWorkout, athlete: AthleteProfile, paceHistory: PaceHistory,
        before cutoff: Date, excluding excludedActivityID: UUID? = nil
    ) -> WorkoutProjection {
        let projected = project(
            workout: workout, athlete: athlete, paceHistory: paceHistory, before: cutoff, excluding: excludedActivityID
        )
        return WorkoutProjection(
            distanceMeters: projected.distanceMeters, duration: projected.duration,
            matchedActivityCount: projected.matchedActivityCount,
            distanceRangeMeters: projected.distanceRangeMeters, durationRange: projected.durationRange
        )
    }

    /// The projected duration and distance of each step of a planned workout, with block
    /// repetitions expanded.
    /// With a non-empty `paceHistory`, forecast as in
    /// ``projection(for:athlete:paceHistory:before:excluding:)``.
    func stepProjections(
        for workout: StructuredWorkout, athlete: AthleteProfile, paceHistory: PaceHistory = .empty,
        before cutoff: Date = .distantFuture, excluding excludedActivityID: UUID? = nil
    ) -> [PlannedWorkoutProjector.StepProjection] {
        PlannedWorkoutProjector(durationEstimator: durationEstimator).stepProjections(
            workout: workout, athlete: athlete, history: paceHistory, before: cutoff, excluding: excludedActivityID
        )
    }

    /// The projected distance/duration/time-in-zone for a planned workout, via
    /// ``PlannedWorkoutProjector``.
    private func project(
        workout: StructuredWorkout, athlete: AthleteProfile, paceHistory: PaceHistory = .empty,
        before cutoff: Date = .distantFuture, excluding excludedActivityID: UUID? = nil
    ) -> PlannedWorkoutProjector.Projection {
        PlannedWorkoutProjector(durationEstimator: durationEstimator).project(
            workout: workout, athlete: athlete, history: paceHistory, before: cutoff, excluding: excludedActivityID
        )
    }

    private func weekStart(containing date: Date, calendar: Calendar) -> Date {
        let components = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        return calendar.date(from: components)!
    }
}
