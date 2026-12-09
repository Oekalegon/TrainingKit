import Foundation

/// How well an activity followed its planned workout (IOS-125): how much of the plan was done and how
/// much of the time was spent on target. Worked out by ``PlanAdherenceCalculator``.
public struct PlanAdherence: Sendable, Hashable {
    /// How one planned step went.
    public struct Step: Sendable, Hashable {
        /// The block of the workout the step is in, from 0.
        public let block: Int
        /// The step's position within its block, from 0.
        public let step: Int
        /// Which repetition of the block this is, from 1.
        public let repetition: Int
        /// The role the step plays in its block.
        public let kind: StepKind
        /// The step's planned duration in seconds: its time goal, or the estimate for a distance or open goal.
        public let plannedSeconds: TimeInterval
        /// The recorded step, or `nil` when the athlete skipped it.
        public let recorded: ActivityStep?
        /// How much of the step was done, 0 to 1: the recorded time over the planned time, or the recorded
        /// distance over the planned distance for a distance goal. 0 for a skipped step; 1 for an open step
        /// that was recorded.
        public let completed: Double
        /// Seconds of the step that were judged against its target: the time with a reading, after the ignored
        /// start. 0 for a step with no target to judge.
        public let scoredSeconds: TimeInterval
        /// Seconds of ``scoredSeconds`` spent inside the target.
        public let secondsInTarget: TimeInterval

        /// The share of the judged time spent in the target, 0 to 1; `nil` when nothing was judged (a skipped
        /// step, a step with no heart-rate or pace target, or no readings in it).
        public var onTarget: Double? { scoredSeconds > 0 ? secondsInTarget / scoredSeconds : nil }
    }

    /// One element per planned step, in the order they are run with block repetitions expanded.
    public let steps: [Step]

    /// How much of the plan was done, 0 to 1: the steps' ``Step/completed`` weighted by their planned time.
    /// A skipped step counts as 0, so it lowers this and nothing else.
    public var completed: Double {
        let planned = steps.reduce(0) { $0 + $1.plannedSeconds }
        guard planned > 0 else { return 0 }
        return steps.reduce(0) { $0 + $1.completed * $1.plannedSeconds } / planned
    }

    /// The share of the judged time spent in the target, 0 to 1, over every step that was judged; `nil` when
    /// no step was. Skipped steps have no judged time, so they do not lower it.
    public var onTarget: Double? {
        let scored = steps.reduce(0) { $0 + $1.scoredSeconds }
        guard scored > 0 else { return nil }
        return steps.reduce(0) { $0 + $1.secondsInTarget } / scored
    }
}
