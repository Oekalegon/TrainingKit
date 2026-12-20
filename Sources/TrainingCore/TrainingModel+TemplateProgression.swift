import Foundation

extension TrainingModel {
    /// The other times the athlete did the template of `plan`'s workout (IOS-134): see ``TemplateProgression``.
    ///
    /// Reads every plan, whatever the loaded window, but only the activities of matching plans from the store (with their
    /// series), so the cost follows the number of times the template was done, not the size of the history. The plan itself is included once it has an activity.
    ///
    /// - Parameter plan: The plan whose workout is the reference.
    /// - Returns: The runs, oldest first; empty when the workout has no template or has not been done before.
    /// - Throws: Whatever the activity store throws.
    public func templateProgression(for plan: PlannedActivity) async throws -> TemplateProgression {
        guard let reference = workouts.first(where: { $0.id == plan.workoutID }), reference.templateID != nil else {
            return .empty
        }
        let matching = Set(workouts.filter { TemplateProgression.matches($0, reference, tolerance: TemplateProgression.defaultTolerance) }
            .map(\.id))
        // The whole plan store, not ``plans``, which only covers the loaded window: the earlier runs are usually older.
        let allPlans = try await stores.planStore.plans(in: Date.distantPast...Date.distantFuture)
        let done = allPlans.filter { matching.contains($0.workoutID) && $0.completedActivityID != nil }
        let activities = try await stores.activityStore.activities(ids: done.compactMap(\.completedActivityID))
        return TemplateProgression(
            workout: reference, plans: done, workouts: workouts, activities: activities, athlete: athlete)
    }
}
