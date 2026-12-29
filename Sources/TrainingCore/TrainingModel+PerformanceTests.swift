import Foundation

/// Reading a performance test's result off its activity (TRN-57).
extension TrainingModel {
    /// The result of the performance test the activity `id` completed.
    ///
    /// Reads the activity, its plan and the plan's workout from the store, not the loaded window.
    ///
    /// - Parameters:
    ///   - id: The activity to measure.
    ///   - measurer: Measures the result; defaults to ``PerformanceTestMeasurer``'s defaults.
    /// - Returns: The result, or `nil` when the activity doesn't exist, isn't linked to a plan, or its plan's
    ///   workout isn't a performance test.
    /// - Throws: ``FieldTestError`` when a test activity can't be measured, or whatever the stores throw.
    public func performanceTestResult(
        forActivity id: UUID, measurer: PerformanceTestMeasurer = PerformanceTestMeasurer()
    ) async throws -> PerformanceTestResult? {
        guard let activity = try await stores.activityStore.activity(id: id),
              let workout = try await plannedWorkout(planID: activity.linkedPlanID) else { return nil }
        return try measurer.measure(
            activity, workout: workout, tags: tags(for: activity),
            gradeModel: athlete.gradeCostModel(asOf: activity.start)
        )
    }
}
