import Foundation
import TrainingCore

/// Runs every ``PlanEvaluator`` rule over a stored or drafted plan, so that `evaluate_plan`, the draft findings and
/// `simulate_plan_change` judge a plan alike (KIT-31).
///
/// The metric rules judge the whole series. The rules that read planned runs (longest run, hard-session spacing, hard
/// sessions per micro, intensity distribution) are about what is still to do, so they report from today on.
struct PlanRuleCheck {
    /// The planned activities of the plan.
    var plans: [PlannedActivity]
    /// The plans' workouts.
    var workouts: [StructuredWorkout]
    /// The plan's cycles, which the micro-cycle rules read.
    var cycles: [TrainingCycle]
    /// The paradigm the plan was made with; `nil` skips the paradigm rules.
    var paradigm: TrainingParadigm?
    /// The race the plan builds towards.
    var targetRace: Race?
    var athlete: AthleteProfile
    var today: Date

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = athlete.timeZone
        return calendar
    }

    /// The first moment a completed run counts for the longest-run rule: its look-back before today.
    ///
    /// - Parameter guardrails: The thresholds, before the paradigm's overrides.
    func runsSince(guardrails: PlanGuardrails = PlanGuardrails()) -> Date {
        let guardrails = paradigm?.resolved(for: targetRace).guardrailOverrides.applied(to: guardrails) ?? guardrails
        let start = calendar.startOfDay(for: today)
        return calendar.date(byAdding: .day, value: -guardrails.longestRunLookBackDays, to: start) ?? start
    }

    /// - Parameters:
    ///   - evaluator: The evaluator to run.
    ///   - metrics: The projected series.
    ///   - races: The races, each at the start of its day.
    ///   - done: The completed runs, from ``runsSince(guardrails:)`` on.
    ///   - guardrails: The thresholds, before the paradigm's overrides.
    /// - Returns: The findings, in chronological order.
    func evaluate(
        with evaluator: PlanEvaluator, metrics: [FitnessMetrics], races: [Race],
        done: [(start: Date, duration: TimeInterval)], guardrails: PlanGuardrails = PlanGuardrails()
    ) -> PlanEvaluation {
        let calendar = calendar
        let start = calendar.startOfDay(for: today)
        let since = runsSince(guardrails: guardrails)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: start) ?? start
        var found = evaluator.evaluate(
            metrics, races: races, cycles: cycles, guardrails: guardrails, sessions: sessions(done: done, since: since, before: tomorrow),
            paradigm: paradigm, targetRace: targetRace
        ).findings
        // A run done today counts for the days after it, but must not be reported as if it were still planned: today's
        // longest-run finding comes from the runs done before today and the planned ones.
        found.removeAll { $0.rule == .longestRun && $0.day == start }
        found += evaluator.evaluate(
            [], races: [], guardrails: guardrails, sessions: sessions(done: done, since: since, before: start),
            paradigm: paradigm, targetRace: targetRace
        ).findings.filter { $0.rule == .longestRun && $0.day == start }
        let current = cycles.first {
            $0.level == .micro && calendar.startOfDay(for: $0.dateRange.lowerBound) <= start
                && start <= calendar.startOfDay(for: $0.dateRange.upperBound)
        }
        // Done runs are compared against, but only planned days are something to report.
        let planned = Set(plans.filter { $0.completedActivityID == nil && $0.date >= start }.map { calendar.startOfDay(for: $0.date) })
        let kept = found.compactMap { finding -> PlanFinding? in
            switch finding.rule {
            case .longestRun:
                return planned.contains(finding.day) ? finding : nil
            case .hardSessionSpacing:
                return finding.day >= start ? finding : nil
            case .intensityDistribution:
                // A micro under way has days behind it whose runs have no known intensity: its shares would be off.
                return finding.day > start ? finding : nil
            case .hardSessionsPerMicro:
                if finding.day >= start { return finding }
                // Dated at the start of the micro under way: still to do something about, so reported today.
                guard let current, current.dateRange.lowerBound == finding.day else { return nil }
                return PlanFinding(
                    day: start, rule: finding.rule, severity: finding.severity, value: finding.value,
                    threshold: finding.threshold, subject: finding.subject)
            default:
                return finding
            }
        }
        return PlanEvaluation(findings: kept.sorted { $0.day < $1.day })
    }

    /// The runs the rules compare: those done from `since` to before `end`, each as easy with its whole duration, and the
    /// planned runs from today that nothing has completed.
    private func sessions(done: [(start: Date, duration: TimeInterval)], since: Date, before end: Date) -> [PlanSession] {
        let calendar = calendar
        let start = calendar.startOfDay(for: today)
        let classifier = PlannedIntensityClassifier()
        let byID = Dictionary(workouts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let recoveryDays = PlanSession.recoveryDays(of: plans, workouts: byID, calendar: calendar)
        let recent = done
            .filter { $0.start >= since && $0.start < end }
            .map { PlanSession(day: calendar.startOfDay(for: $0.start), seconds: $0.duration, intensity: .low, speed: .slow) }
        let coming = plans.compactMap { plan -> PlanSession? in
            guard plan.completedActivityID == nil, plan.date >= start, let workout = byID[plan.workoutID], workout.sport == .running
            else { return nil }
            return classifier.session(on: calendar.startOfDay(for: plan.date), for: workout, athlete: athlete)
        }
        return (recent + coming).map { $0.markingRecovery(on: recoveryDays) }
    }
}
