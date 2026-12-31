import Foundation
import TrainingCore

/// The performance test templates as the draft tools use them (TRN-62): a test is planned by its template's id,
/// which makes the workout in the draft. The workout keeps the template's purpose, so its result is measured, and
/// its `StructuredWorkout.templateID`, so the plan follows the template's default course.
enum TestWorkouts {
    /// The parameter `steadyMinutes` sets: the drift run's steady part.
    private static let durationKey = "duration"

    /// Which tests fit which race and when to place them, as told to the model. The same choices as the plan generator's
    /// `PerformanceTestOptions`.
    static let guidance = """
        Performance tests show progress: list_workouts returns them in tests, and add_planned_activity takes a test's templateID \
        as workoutID. By target race: trail or ultra, climb time trial and 30-minute threshold test taking turns, with a drift run \
        of 60 minutes (90 for an ultra); up to 7.5 km, 3 km time trial and threshold test taking turns; up to 10.5 km, 5 km time \
        trial and threshold test; longer, threshold test and a 60-minute drift run. A max heart rate test once, at the start, if the \
        athlete wants it. Place tests at the end of recovery micro-cycles: a hard test in place of the last hard session, a drift \
        run in place of the long run, never on top of them. None in a taper or in the last 21 days before the target race. Compare \
        only the same test on the same course.
        """

    /// The templates that are tests (those with a purpose), built-in first, then the athlete's own. A template the
    /// athlete removed, kept only because plans still use it, is left out.
    static func templates(_ context: ToolContext) async throws -> [WorkoutTemplate] {
        let own = try await context.stores.templateStore?.templates() ?? []
        return (BuiltInWorkoutTemplates.all + own).filter { $0.purpose != .general && $0.archivedDate == nil }
    }

    /// The workout for `id` when it is a test template's, `nil` when it is not (a workout's id, then).
    ///
    /// - Parameters:
    ///   - id: The `workoutID` a draft tool was given.
    ///   - steadyMinutes: The length of the steady part, for a test that has one.
    ///   - templates: ``templates(_:)``.
    /// - Throws: ``DraftRefused`` when `steadyMinutes` is given for anything but a test with a steady part, or is out of range.
    static func workout(for id: UUID, steadyMinutes: Double?, in templates: [WorkoutTemplate]) throws -> StructuredWorkout? {
        guard let template = templates.first(where: { $0.id == id }) else {
            guard steadyMinutes == nil else {
                throw DraftRefused("steadyMinutes goes with a drift run's templateID from list_workouts, not with a workout's id.")
            }
            return nil
        }
        var values: [String: Double] = [:]
        if let steadyMinutes {
            guard let parameter = template.parameters.first(where: { $0.key == durationKey }) else {
                throw DraftRefused("\(template.name) has no steady part to set: leave steadyMinutes out.")
            }
            guard steadyMinutes.isFinite, steadyMinutes > 0, steadyMinutes <= 1_440 else {
                throw DraftRefused("steadyMinutes must be a number of minutes.")
            }
            if let range = parameter.range, !range.contains(steadyMinutes * 60) {
                throw DraftRefused(
                    "steadyMinutes of \(template.name) is \(Int(range.lowerBound / 60)) to \(Int(range.upperBound / 60)).")
            }
            values[durationKey] = steadyMinutes * 60
        }
        return try template.instantiate(name: template.defaultTitle(values: values), values: values)
    }

    /// The id of the draft's workout that is `made`, adding it when the draft has none like it, so that the same test
    /// planned again is the same workout.
    static func add(_ made: StructuredWorkout, to workouts: inout [StructuredWorkout]) -> UUID {
        let same = workouts.first {
            // A copy the athlete moved to another venue, a track say, is another workout.
            $0.templateID == made.templateID && $0.purpose == made.purpose && $0.name == made.name && $0.blocks == made.blocks
                && $0.venue == made.venue && $0.sessionType == made.sessionType
        }
        if let same { return same.id }
        workouts.append(made)
        return made.id
    }
}
