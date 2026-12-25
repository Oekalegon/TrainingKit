import Foundation
import TrainingCore

/// `evaluate_plan`: checks the active plan's projected fitness against the guardrails and returns what it finds.
///
/// It reads the committed plan. To check a change before it is committed, `simulate_plan_change` (``SimulatePlanChangeTool``)
/// runs the same rules on the draft and on proposed workouts.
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
        /// Whether there is no finding of `risk` severity. It says nothing when `daysProjected` is 0: with no plan there is
        /// nothing to check.
        public var isAcceptable: Bool
        /// How many days of the range are projected from the plan, the days the rules can say anything about.
        public var daysProjected: Int
        public var findings: [Finding]
        /// Whether later findings were left out; `isAcceptable` judges all of them.
        public var truncated: Bool
        public var notes: [String]
    }

    public static let name = "evaluate_plan"
    public static let description = """
        Checks the active plan's projected fitness in a date range against the training guardrails (form band, monotony, strain, \
        race-day form, and planned runs from today against the weekday preferences) and lists each finding with its day, rule, severity (info, warning, risk), value and threshold. \
        The athlete decides what to do about them. \
        At most two years, and the earliest 200 findings (truncated says when there are more).
        """
    public static let isMutating = false

    /// The most findings returned, the earliest.
    public static let maximumFindings = 200

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let zone = context.athlete.timeZone
        let range = try ToolDay.range(from: input.from, to: input.to, in: zone)
        let days = ToolDay.dayCount(range, in: zone)
        guard days <= GetFitnessMetricsTool.maximumDays else {
            throw GetFitnessMetricsTool.RangeTooLong(days: days, maximum: GetFitnessMetricsTool.maximumDays)
        }
        let series = try await ToolSeries.metrics(through: range, context: context)
        async let cycles = context.stores.activeCycles(in: range)
        let horizon = ToolSeries.horizon(after: range.upperBound, today: context.today)
        async let races = context.stores.raceStore.races(in: min(context.today, range.lowerBound)...horizon)
        // The race-day rule matches a race to a series day exactly, and series days are midnights: a race stored with a time of
        // day would be skipped, so each race is moved to the start of its day in the athlete's time zone.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let dayRaces = try await races.map { race -> Race in
            var moved = race
            moved.date = calendar.startOfDay(for: race.date)
            return moved
        }
        let evaluation = PlanEvaluator().evaluate(series, races: dayRaces, cycles: try await cycles)
        async let plans = context.stores.activePlannedActivities(in: range.lowerBound...horizon)
        async let library = context.stores.workoutStore.workouts()
        let weekdays = PlanEvaluator().weekdayFindings(
            plans: try await plans, workouts: try await library, athlete: context.athlete, from: max(context.today, range.lowerBound))
        let findings = (evaluation.findings + weekdays).sorted { $0.day < $1.day }.filter { range.contains($0.day) }.map {
            Finding(
                day: ToolDay.string($0.day, in: zone), rule: ToolNames.snake($0.rule), severity: ToolNames.snake($0.severity),
                value: $0.value, threshold: $0.threshold, subject: $0.subject)
        }
        let projected = series.filter { range.contains($0.day) && $0.isProjected }.count
        var notes = [
            "The longest-run and paradigm rules need the planned sessions and a training paradigm; they are not run here.",
            "Rules run on the projected series (get_fitness_metrics); the first 42 days of the athlete's history are skipped as warm-up.",
        ]
        if projected == 0 {
            notes.insert("No day of this range is projected from a plan, so nothing was checked: no findings does not mean the plan is fine.", at: 0)
        }
        return Output(
            from: input.from, to: input.to, isAcceptable: !findings.contains { $0.severity == "risk" }, daysProjected: projected,
            findings: Array(findings.prefix(Self.maximumFindings)),
            truncated: findings.count > Self.maximumFindings, notes: notes)
    }
}
