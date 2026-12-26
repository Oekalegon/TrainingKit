import Foundation
import TrainingCore

/// `simulate_plan_change`: what the load and fitness series would be with other workouts planned, against the approved plan
/// (KIT-21).
///
/// It tries the draft, with any proposed additions and removals on top, and changes neither the draft nor the stores.
public struct SimulatePlanChangeTool: TrainingTool {
    /// What to try, and the days to report.
    public struct Input: ToolInput {
        /// A workout to try on one day: a library or drafted workout, a load, or both.
        public struct Entry: Codable, Sendable {
            /// The day, `yyyy-MM-dd`, today or later.
            public var date: String
            /// An id from `list_workouts` or `create_workout`. Leave out to try a bare load.
            public var workoutID: UUID?
            /// A load in TRIMP units, in place of the workout's estimate; needed without `workoutID`.
            public var expectedLoad: Double?

            public init(date: String, workoutID: UUID? = nil, expectedLoad: Double? = nil) {
                self.date = date
                self.workoutID = workoutID
                self.expectedLoad = expectedLoad
            }
        }

        /// Workouts to try on top of the draft, at most 100.
        public var add: [Entry]?
        /// Planned workout ids to try without, at most 100.
        public var remove: [UUID]?
        /// The first day to report, `yyyy-MM-dd`; today when left out.
        public var from: String?
        /// The last day to report, included; the last planned day or race when left out.
        public var to: String?
        /// `daily` or `weekly`; weekly by default for a range over 60 days, daily otherwise.
        public var resolution: String?

        public init(
            add: [Entry]? = nil, remove: [UUID]? = nil, from: String? = nil, to: String? = nil, resolution: String? = nil
        ) {
            self.add = add
            self.remove = remove
            self.from = from
            self.to = to
            self.resolution = resolution
        }

        public static let example = Input(
            add: [Entry(date: "2027-01-04", workoutID: UUID(uuidString: "00000000-0000-0000-0000-000000000001"), expectedLoad: 60)],
            remove: [UUID(uuidString: "00000000-0000-0000-0000-000000000002")!], from: "2027-01-01", to: "2027-01-31",
            resolution: "daily")
    }

    /// One day, or one week: the tried plan's numbers, and the approved plan's next to them.
    public struct Row: Codable, Sendable, Equatable {
        /// The day, or the first day of the week, `yyyy-MM-dd`.
        public var day: String
        /// The day's load in TRIMP units, or the week's total, with the change.
        public var load: Double
        public var ctl: Double
        public var atl: Double
        public var tsb: Double
        public var approvedLoad: Double
        public var approvedCtl: Double
        public var approvedAtl: Double
        public var approvedTsb: Double
        /// How many days of the range the row covers: 1 for a daily row, up to 7 for a weekly one.
        public var daysIncluded: Int
        /// Whether any part is projected from the plan rather than measured.
        public var isProjected: Bool
        /// Whether the averages are still warming up and should not be trusted.
        public var isWarmingUp: Bool
    }

    /// A guardrail finding, as ``DraftSupport/Finding``, and whether the change brings it.
    public struct Finding: Codable, Sendable, Equatable {
        public var day: String
        public var rule: String
        public var severity: String
        public var value: Double
        public var threshold: Double
        public var subject: String?
        /// Whether the approved plan doesn't have it.
        public var isNew: Bool
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        public var from: String
        public var to: String
        public var resolution: String
        public var rows: [Row]
        /// Whether the tried plan has no finding of `risk` severity in the range.
        public var isAcceptable: Bool
        /// The same of the approved plan.
        public var approvedIsAcceptable: Bool
        /// The tried plan's findings in the range: new ones first, then the most severe, at most 20.
        public var findings: [Finding]
        public var findingCount: Int
        /// Findings of the approved plan that the tried plan no longer has, at most 20.
        public var resolved: [Finding]
        public var resolvedCount: Int
        /// What the numbers rest on.
        public var assumptions: [String]
    }

    public static let name = "simulate_plan_change"
    public static let description = """
        What if: the projected daily or weekly load, CTL (fitness), ATL (fatigue) and TSB (form) with the draft and any \
        workouts you add or remove here, next to the approved plan's, with the guardrail findings that appear or disappear. \
        It changes nothing, not even the draft: use add_planned_activity for that. add takes a date with a workoutID, an \
        expectedLoad (TRIMP), or both. Daily rows cover at most 186 days.
        """
    public static let isMutating = false

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let zone = context.athlete.timeZone
        let today = DraftSupport.start(of: context.today, context)
        let added = input.add ?? []
        let removed = Set(input.remove ?? [])
        guard added.count <= DraftSupport.maximumItems, removed.count <= DraftSupport.maximumItems else {
            throw DraftRefused("Give at most \(DraftSupport.maximumItems) workouts to add and as many ids to remove.")
        }
        let entries = try added.map { entry -> (day: Date, entry: Input.Entry) in
            try DraftSupport.checkLoad(entry.expectedLoad)
            guard entry.workoutID != nil || entry.expectedLoad != nil else {
                throw DraftRefused("Give a workoutID or an expectedLoad for \(entry.date).")
            }
            return (try DraftSupport.upcomingDay(entry.date, context), entry)
        }
        let from = try input.from.map { try reportedDay($0, context) } ?? today
        let requestedEnd = try input.to.map { try reportedDay($0, context) }
        if let requestedEnd, requestedEnd < from {
            throw ToolDay.RangeError(from: input.from ?? ToolDay.string(from, in: zone), to: input.to ?? "")
        }

        // A tried day after the range still belongs to the series, but the rows stop at `to`.
        let comparison = try await context.sandbox.compare(
            engine: DefaultSeriesEngine(estimator: ToolForecast.estimator(context)), evaluator: PlanEvaluator(), today: context.today, through: requestedEnd ?? from
        ) { draft in
            for id in removed {
                draft.plans.remove(at: try DraftSupport.editableIndex(of: id, in: draft.plans, today: today))
            }
            let known = Set(draft.workouts.map(\.id))
            // Stands in for the workout of an entry that gives a load only.
            let bare = StructuredWorkout(name: "Load", sport: .running, blocks: [])
            draft.workouts.append(bare)
            for (day, entry) in entries {
                if let id = entry.workoutID, !known.contains(id) {
                    throw DraftRefused("There is no workout \(id.uuidString). Use list_workouts or create_workout.")
                }
                draft.plans.append(
                    PlannedActivity(workoutID: entry.workoutID ?? bare.id, date: day, expectedLoadOverride: entry.expectedLoad))
            }
        }

        let lastDay = comparison.proposed.metrics.last?.day ?? today
        // A plan further ahead than the draft reaches would make an endless list.
        let limit = today.addingTimeInterval(Double(DraftSupport.maximumDaysAhead) * 86_400)
        let to = requestedEnd ?? max(from, min(lastDay, limit))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let days = (calendar.dateComponents([.day], from: from, to: to).day ?? 0) + 1
        let weekly: Bool
        switch input.resolution?.lowercased() {
        case nil: weekly = days > 60
        case "daily": weekly = false
        case "weekly": weekly = true
        case .some(let other): throw GetFitnessMetricsTool.UnknownResolution(text: other)
        }
        if !weekly, days > GetFitnessMetricsTool.maximumDailyDays {
            throw GetFitnessMetricsTool.TooManyDailyRows(days: days, maximum: GetFitnessMetricsTool.maximumDailyDays)
        }

        let range = from...to
        let approved = findings(comparison.approved, in: range, zone: zone)
        let proposed = findings(comparison.proposed, in: range, zone: zone)
        let approvedKeys = Set(approved.map(Key.init))
        let proposedKeys = Set(proposed.map(Key.init))
        let marked = proposed.map { finding -> Finding in
            var finding = finding
            finding.isNew = !approvedKeys.contains(Key(finding))
            return finding
        }.sorted { ($0.isNew ? 0 : 1, rank($0.severity), $0.day) < ($1.isNew ? 0 : 1, rank($1.severity), $1.day) }
        let gone = approved.filter { !proposedKeys.contains(Key($0)) }
            .sorted { (rank($0.severity), $0.day) < (rank($1.severity), $1.day) }

        return Output(
            from: ToolDay.string(from, in: zone), to: ToolDay.string(to, in: zone), resolution: weekly ? "weekly" : "daily",
            rows: rows(comparison, in: range, weekly: weekly, athlete: context.athlete),
            isAcceptable: !marked.contains { $0.severity == "risk" },
            approvedIsAcceptable: !approved.contains { $0.severity == "risk" },
            findings: Array(marked.prefix(DraftSupport.maximumFindings)), findingCount: marked.count,
            resolved: Array(gone.prefix(DraftSupport.maximumFindings)), resolvedCount: gone.count,
            assumptions: assumptions(
                context, diff: comparison.draft, added: entries.count, removed: removed.count,
                addsToday: entries.contains { $0.day == today }))
    }

    /// The start of a day to report on: today or later, and no further ahead than the draft reaches.
    private func reportedDay(_ text: String, _ context: ToolContext) throws -> Date {
        let day = try ToolDay.start(of: text, in: context.athlete.timeZone)
        guard day >= DraftSupport.start(of: context.today, context) else {
            throw DraftRefused("\(text) is in the past. This reports today and later; use get_fitness_metrics for earlier days.")
        }
        return try DraftSupport.upcomingDay(text, context)
    }

    /// What makes two findings the same one. The severity counts: form that was too fresh and becomes overtired is one rule
    /// but another finding.
    private struct Key: Hashable {
        let day: String
        let rule: String
        let severity: String
        let subject: String?

        init(_ finding: Finding) {
            day = finding.day
            rule = finding.rule
            severity = finding.severity
            subject = finding.subject
        }
    }

    private func rank(_ severity: String) -> Int {
        severity == "risk" ? 0 : severity == "warning" ? 1 : 2
    }

    private func findings(_ result: SimulationResult, in range: ClosedRange<Date>, zone: TimeZone) -> [Finding] {
        result.evaluation.findings.filter { range.contains($0.day) }.map {
            Finding(
                day: ToolDay.string($0.day, in: zone), rule: ToolNames.snake($0.rule), severity: ToolNames.snake($0.severity),
                value: $0.value, threshold: $0.threshold, subject: $0.subject, isNew: false)
        }
    }

    private func rows(
        _ comparison: PlanComparison, in range: ClosedRange<Date>, weekly: Bool, athlete: AthleteProfile
    ) -> [Row] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = athlete.timeZone
        calendar.firstWeekday = athlete.weekStartsOn.rawValue
        let approved = Dictionary(comparison.approved.metrics.map { ($0.day, $0) }, uniquingKeysWith: { _, latest in latest })
        let days = comparison.proposed.metrics.filter { range.contains($0.day) }
        let groups = Dictionary(grouping: days) {
            weekly ? calendar.dateInterval(of: .weekOfYear, for: $0.day)?.start ?? $0.day : $0.day
        }
        // One decimal is more than the estimates are good for, and keeps a long result small.
        func round1(_ value: Double) -> Double { (value * 10).rounded() / 10 }
        return groups.keys.sorted().compactMap { start in
            guard let group = groups[start]?.sorted(by: { $0.day < $1.day }), let last = group.last,
                let approvedLast = approved[last.day]
            else { return nil }
            return Row(
                day: ToolDay.string(start, in: athlete.timeZone), load: round1(group.reduce(0) { $0 + $1.load }),
                ctl: round1(last.ctl), atl: round1(last.atl), tsb: round1(last.tsb),
                approvedLoad: round1(group.reduce(0) { $0 + (approved[$1.day]?.load ?? 0) }),
                approvedCtl: round1(approvedLast.ctl), approvedAtl: round1(approvedLast.atl),
                approvedTsb: round1(approvedLast.tsb), daysIncluded: group.count,
                isProjected: group.contains { $0.isProjected }, isWarmingUp: group.contains { $0.isWarmingUp })
        }
    }

    private func assumptions(
        _ context: ToolContext, diff: SandboxDiff, added: Int, removed: Int, addsToday: Bool
    ) -> [String] {
        let tried: String
        if diff.isEmpty {
            tried = "Nothing is drafted, so the tried plan is the approved plan"
        } else if let plan = diff.newPlan {
            tried = "The tried plan is the drafted new plan \"\(plan.name)\""
        } else {
            tried = "The tried plan is the drafted change to the current plan"
        }
        var assumptions = [
            "\(tried), with \(added) workouts added and \(removed) removed for this call only.",
            "Days before today are the recorded activities, the same in both. Today (\(ToolDay.string(context.today, in: context.athlete.timeZone))) is what was recorded, or the plan when nothing is; later days assume every planned workout is done as planned.",
            "A planned workout's load is estimated (TRIMP) unless a load was set by hand; races add their expected load.",
            "CTL is a 42-day and ATL a 7-day weighted average of daily load; TSB on a day is the previous day's CTL minus its ATL.",
            "The approved plan and the recorded activities are as they were when this draft, or this call's snapshot, was taken.",
            "Guardrails run on form (TSB), monotony, strain, race-day form, longest-run increase and the weekday preferences. The paradigm rules run only for a plan that stores its paradigm.",
        ]
        if addsToday {
            assumptions.append("A workout added today doesn't count when an activity is already recorded today.")
        }
        return assumptions
    }
}
