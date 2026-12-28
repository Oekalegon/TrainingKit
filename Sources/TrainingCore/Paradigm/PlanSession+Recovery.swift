import Foundation

extension PlanSession {
    /// The days on which only recovery runs are planned, of any sport's plans, done or not. ``PlanRule/tsbBand`` needs it
    /// because a caller often has only the running sessions: a ride planned on the day must still count.
    ///
    /// - Parameters:
    ///   - plans: All planned activities, of every sport.
    ///   - workouts: The plans' workouts by id; a plan whose workout is missing makes its day no recovery day.
    ///   - calendar: The athlete's calendar.
    /// - Returns: The start of each such day.
    public static func recoveryDays(of plans: [PlannedActivity], workouts: [UUID: StructuredWorkout], calendar: Calendar) -> Set<Date> {
        Set(
            Dictionary(grouping: plans, by: { calendar.startOfDay(for: $0.date) }).filter { _, day in
                day.allSatisfy { workouts[$0.workoutID]?.isRecoveryRun == true }
            }.keys)
    }

    /// The session with ``isRecoveryRun`` set to whether its day is one of `recoveryDays`: what was run on such a day counts
    /// as recovery, and a recovery run on a day with other training does not.
    ///
    /// - Parameter recoveryDays: From ``recoveryDays(of:workouts:calendar:)``.
    /// - Returns: The marked session.
    public func markingRecovery(on recoveryDays: Set<Date>) -> PlanSession {
        PlanSession(
            day: day, seconds: seconds, intensity: intensity, speed: speed, isLongRun: isLongRun,
            isBlockSession: isBlockSession, isRecoveryRun: recoveryDays.contains(day))
    }
}
