import TrainingCore

/// A summary of how a ``PlanSandbox``'s working set diverges from what it was snapshotted from, for a confirmation
/// UI to show before the user commits.
public struct SandboxDiff: Sendable, Equatable {
    /// Added/removed/modified entries of one entity kind, keyed by identity (not equality):
    /// an entry with the same `id` in both the baseline and the working set but different field
    /// values is `modified`, not one `removed` and one `added`.
    public struct Change<Value: Identifiable & Sendable & Equatable>: Sendable, Equatable where Value.ID: Sendable {
        public let added: [Value]
        public let removed: [Value]
        /// The new values of the changed entries.
        public let modified: [Value]
        /// The values the entries in ``modified`` had, in the same order.
        public let previous: [Value]

        public var isEmpty: Bool { added.isEmpty && removed.isEmpty && modified.isEmpty }

        init(baseline: [Value], current: [Value]) {
            let baselineByID = Dictionary(baseline.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let currentByID = Dictionary(current.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

            added = current.filter { baselineByID[$0.id] == nil }
            removed = baseline.filter { currentByID[$0.id] == nil }
            modified = current.filter { entry in
                guard let baselineEntry = baselineByID[entry.id] else { return false }
                return baselineEntry != entry
            }
            previous = modified.compactMap { baselineByID[$0.id] }
        }
    }

    /// Planned workouts. In a new plan's draft, `removed` are those of the current plan that the new one doesn't have.
    public let plans: Change<PlannedActivity>
    /// Library workouts. `added` holds only those the draft schedules; a commit writes no other new ones.
    public let workouts: Change<StructuredWorkout>
    public let cycles: Change<TrainingCycle>
    /// The training plan a commit would make the active one, or `nil` when the draft edits the current plan.
    public let newPlan: TrainingPlan?
    /// The draft's ``PlanSandbox/revision`` this describes; pass it to ``PlanSandbox/commit(to:expectedRevision:today:)``
    /// so that only what was reviewed is written.
    public let revision: Int

    public var isEmpty: Bool { plans.isEmpty && workouts.isEmpty && cycles.isEmpty && newPlan == nil }
}
