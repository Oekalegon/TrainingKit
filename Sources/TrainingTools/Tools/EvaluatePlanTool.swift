import Foundation
import TrainingCore

/// `evaluate_plan`: checks the active plan's projected fitness against the guardrails and returns what it finds.
///
/// It reads the committed plan. To check a change before it is committed, the sandbox's `simulate` tool (KIT-21) runs the same
/// rules on the working copy.
public struct EvaluatePlanTool: TrainingTool {
    /// The range to report findings for.
    public struct Input: ToolInput {
        /// The first day, `yyyy-MM-dd`, in the athlete's time zone.
        public var from: String
        /// The last day, `yyyy-MM-dd`, included.
        public var to: String

        public init(from: String, to: String) {
            self.from = from
            self.to = to
        }

        public static let example = Input(from: "2026-12-21", to: "2027-02-28")
    }

    /// One finding.
    public struct Finding: Codable, Sendable, Equatable {
        /// The day it applies to, `yyyy-MM-dd`.
        public var day: String
        /// The rule, for example `tsb_band`, `monotony`, `strain`, `race_day_tsb`.
        public var rule: String
        /// `info`, `warning` or `risk`.
        public var severity: String
        /// The value that was found and the threshold it was held against, in the rule's own unit.
        public var value: Double
        public var threshold: Double
        /// What the finding is about, when more than the day, for example a race name.
        public var subject: String?
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        public var from: String
        public var to: String
        /// Whether there is no finding of `risk` severity.
        public var isAcceptable: Bool
        public var findings: [Finding]
        public var notes: [String]
    }

    public static let name = "evaluate_plan"
    public static let description = """
        Checks the active plan's projected fitness in a date range against the training guardrails (form band, monotony, strain, \
        race-day form) and lists each finding with its day, rule, severity (info, warning, risk), value and threshold. \
        The athlete decides what to do about them.
        """
    public static let isMutating = false

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let zone = context.athlete.timeZone
        let range = try ToolDay.range(from: input.from, to: input.to, in: zone)
        let series = try await ToolSeries.metrics(through: range, context: context)
        async let cycles = context.stores.activeCycles(in: range)
        async let races = context.stores.raceStore.races(in: min(context.today, range.lowerBound)...max(range.upperBound, context.today).addingTimeInterval(180 * 86_400))
        let evaluation = PlanEvaluator().evaluate(series, races: try await races, cycles: try await cycles)
        let findings = evaluation.findings.filter { range.contains($0.day) }.map {
            Finding(
                day: ToolDay.string($0.day, in: zone), rule: ToolNames.snake($0.rule), severity: ToolNames.snake($0.severity),
                value: $0.value, threshold: $0.threshold, subject: $0.subject)
        }
        return Output(
            from: input.from, to: input.to, isAcceptable: !findings.contains { $0.severity == "risk" }, findings: findings,
            notes: [
                "Rules run on the projected series (get_fitness_metrics). Without a plan after today there is nothing to project and few findings.",
                "The longest-run and paradigm rules need the planned sessions and a training paradigm; they are not run here.",
            ])
    }
}
