import TrainingCore

/// The result of ``PlanSandbox/simulate(engine:evaluator:)``: the projected fitness series over
/// the sandbox's current working set, and what ``PlanEvaluator`` makes of it.
public struct SimulationResult: Sendable, Equatable {
    /// The projected day-by-day fitness series over the sandbox's current working set.
    public let metrics: [FitnessMetrics]
    /// What ``PlanEvaluator`` makes of `metrics` against the guardrails `simulate` was called with.
    public let evaluation: PlanEvaluation

    public init(metrics: [FitnessMetrics], evaluation: PlanEvaluation) {
        self.metrics = metrics
        self.evaluation = evaluation
    }
}

/// The approved plan and a variant of the draft, simulated from the same data by
/// ``PlanSandbox/compare(engine:evaluator:today:guardrails:through:applying:)``.
public struct PlanComparison: Sendable, Equatable {
    /// The draft as it was when it was simulated, without the tried change.
    public let draft: SandboxDiff
    /// The approved plan, as the sandbox was snapshotted from it.
    public let approved: SimulationResult
    /// The draft with the tried change on top.
    public let proposed: SimulationResult

    /// Creates a comparison.
    public init(draft: SandboxDiff, approved: SimulationResult, proposed: SimulationResult) {
        self.draft = draft
        self.approved = approved
        self.proposed = proposed
    }
}
