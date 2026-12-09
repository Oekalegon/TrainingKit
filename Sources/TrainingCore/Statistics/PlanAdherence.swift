import Foundation

/// How well an activity followed its planned workout (IOS-125): how much of the plan was done and how
/// much of the time was spent on target. Worked out by ``PlanAdherenceCalculator``.
public struct PlanAdherence: Sendable, Hashable {
    /// Whether and why a step's time in target could be worked out.
    public enum Judgement: Sendable, Hashable {
        /// Judged against its heart-rate or pace target.
        case judged
        /// The athlete skipped the step.
        case skipped
        /// The step has no heart-rate or pace target (a power or effort target, or none).
        case notTargeted
        /// The step has a zone target that could not be turned into bpm (no zone settings on the day, or a zone with no range).
        case unresolvedTarget
        /// The step was done but no readings fall in the judged part of it.
        case noReadings
    }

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

        /// Whether the step was judged, and if not why.
        public let judgement: Judgement

        /// The share of the judged time spent in the target, 0 to 1; `nil` when nothing was judged, see
        /// ``judgement``.
        public var onTarget: Double? { scoredSeconds > 0 ? secondsInTarget / scoredSeconds : nil }

        /// Creates a step's result.
        ///
        /// - Parameters:
        ///   - block: The block of the workout, from 0.
        ///   - step: The position within the block, from 0.
        ///   - repetition: Which repetition of the block, from 1.
        ///   - kind: The role of the step.
        ///   - plannedSeconds: The planned duration in seconds.
        ///   - recorded: The recorded step, or `nil` if skipped.
        ///   - completed: How much was done, 0 to 1.
        ///   - scoredSeconds: Seconds judged against the target.
        ///   - secondsInTarget: Seconds of `scoredSeconds` in the target.
        ///   - judgement: Whether the step was judged; defaults to `.judged` when `scoredSeconds` is above 0, else `.noReadings`.
        public init(
            block: Int, step: Int, repetition: Int, kind: StepKind, plannedSeconds: TimeInterval, recorded: ActivityStep?,
            completed: Double, scoredSeconds: TimeInterval, secondsInTarget: TimeInterval, judgement: Judgement? = nil
        ) {
            self.block = block
            self.step = step
            self.repetition = repetition
            self.kind = kind
            self.plannedSeconds = plannedSeconds
            self.recorded = recorded
            self.completed = completed
            self.scoredSeconds = scoredSeconds
            self.secondsInTarget = secondsInTarget
            self.judgement = judgement ?? (scoredSeconds > 0 ? .judged : .noReadings)
        }
    }

    /// One element per planned step, in the order they are run with block repetitions expanded.
    public let steps: [Step]

    /// Creates a result.
    ///
    /// - Parameter steps: One element per planned step, in the order they are run.
    public init(steps: [Step]) {
        self.steps = steps
    }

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
