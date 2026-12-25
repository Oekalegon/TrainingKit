import Foundation

/// The weekday rule, which checks the planned runs against the athlete's ``RunAvailability``.
extension PlanEvaluator {
    /// Checks the planned runs from `from` on against the days and run types the athlete set.
    ///
    /// Every finding is a ``PlanRule/weekdayPreference`` ``Severity/warning``, dated at the start of the day
    /// in the athlete's time zone, with what was broken as its ``PlanFinding/subject``:
    ///
    /// | Subject | Breach | `value` / `threshold` |
    /// |---|---|---|
    /// | `unavailableDay` | a run on a day the athlete can't run; nothing else is reported for that day | runs / 0 |
    /// | `runType.<type>` | a ``RunType`` the day doesn't allow (``RunAvailability/runTypes(on:)``) | runs of it / 0 |
    /// | `longRunPart` | a long run on a day with no part that fits one | 1 / 0 |
    /// | `runsPerDay` | more runs than ``RunAvailability/runs(on:)`` | runs / wanted |
    ///
    /// A workout's ``SessionType`` maps to a run type by name, except that `tempo` is ``RunType/threshold``.
    /// Hill repeats fit a day that allows `threshold` or `interval`, or `easy` when their planned intensity is
    /// low (short hill sprints in an easy run). Races, and workouts without a session type, have no type to check.
    /// Whether a day is preferably kept free is not checked. With no availability set, nothing is checked.
    ///
    /// - Parameters:
    ///   - plans: The planned activities. Completed ones count towards the runs of a day but are not judged by type.
    ///   - workouts: The workouts the plans refer to; a plan whose workout is missing or isn't a run is ignored.
    ///   - athlete: Supplies the availability, the time zone and the zones hill repeats are judged with.
    ///   - from: The first day to check; earlier days are history.
    /// - Returns: The findings in chronological order.
    public func weekdayFindings(
        plans: [PlannedActivity], workouts: [StructuredWorkout], athlete: AthleteProfile, from: Date
    ) -> [PlanFinding] {
        let availability = athlete.runAvailability
        guard !availability.slots.isEmpty else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = athlete.timeZone
        let first = calendar.startOfDay(for: from)
        let library = Dictionary(workouts.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })

        let runs = plans.compactMap { plan -> (day: Date, plan: PlannedActivity, workout: StructuredWorkout)? in
            guard plan.date >= first, let workout = library[plan.workoutID], workout.sport == .running,
                  workout.sessionType != .race else { return nil }
            return (calendar.startOfDay(for: plan.date), plan, workout)
        }

        var findings: [PlanFinding] = []
        for (day, onDay) in Dictionary(grouping: runs, by: \.day) {
            let open = onDay.filter { $0.plan.completedActivityID == nil }
            guard !open.isEmpty, let weekday = Weekday(rawValue: calendar.component(.weekday, from: day)) else { continue }
            func add(_ subject: String, _ value: Int, _ threshold: Int) {
                findings.append(PlanFinding(
                    day: day, rule: .weekdayPreference, severity: .warning, value: Double(value), threshold: Double(threshold),
                    subject: subject))
            }
            guard !availability[weekday].isEmpty else {
                add("unavailableDay", onDay.count, 0)
                continue
            }
            let allowed = availability.runTypes(on: weekday)
            var wrong: [RunType: Int] = [:]
            for run in open {
                let fitting = fittingRunTypes(run.workout, athlete: athlete)
                if let type = fitting.first, allowed.isDisjoint(with: fitting) { wrong[type, default: 0] += 1 }
            }
            for (type, count) in wrong { add("runType.\(type.rawValue)", count, 0) }
            if open.contains(where: { $0.workout.isLongRun }),
               !availability[weekday].contains(where: { availability[weekday, $0].longRunPossible }) {
                add("longRunPart", 1, 0)
            }
            if onDay.count > availability.runs(on: weekday) { add("runsPerDay", onDay.count, availability.runs(on: weekday)) }
        }
        return findings.sorted { ($0.day, $0.subject ?? "") < ($1.day, $1.subject ?? "") }
    }

    /// The run types `workout` may count as, the one it is named by first; empty when there is nothing to check.
    private func fittingRunTypes(_ workout: StructuredWorkout, athlete: AthleteProfile) -> [RunType] {
        switch workout.sessionType {
        case .easy: return [.easy]
        case .long: return [.long]
        case .recovery: return [.recovery]
        case .tempo: return [.threshold]
        case .interval: return [.interval]
        case .hillRepeats:
            let intensity = PlannedIntensityClassifier().assess(workout, athlete: athlete).category
            return intensity == .low || intensity == .veryLow ? [.interval, .threshold, .easy] : [.interval, .threshold]
        case .race, nil: return []
        }
    }
}
