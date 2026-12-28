/// Which guardrail a ``PlanFinding`` came from.
///
/// ``weekdayPreference`` comes from ``PlanEvaluator/weekdayFindings(plans:workouts:athlete:from:)``, which
/// needs the planned activities and the athlete. Of the others, the first four run on `[FitnessMetrics]`
/// alone; ``longestRun`` reads the `sessions`
/// parameter of ``PlanEvaluator/evaluate(_:races:cycles:guardrails:sessions:paradigm:targetRace:)`` and finds
/// nothing without them. The last three are the paradigm rules: they run only when a
/// ``TrainingParadigm`` is supplied, and the two that read micros also need `cycles`.
public enum PlanRule: Sendable, Codable, Hashable {
    /// A day's monotony against ``PlanGuardrails/maxMonotony``.
    case monotony
    /// A day's strain percentile within the athlete's own trailing distribution, against
    /// ``PlanGuardrails/maxStrainPercentile``. Not checked for a series with fewer than 14 days of
    /// real strain: a plan that ramps up from no history has only itself to be compared with.
    case strain
    /// TSB on a ``Race/date`` against ``PlanGuardrails/minTSBOnRaceDay``/``PlanGuardrails/maxTSBOnRaceDay``.
    case raceDayTSB
    /// Any day's TSB against ``PlanGuardrails/minAcceptableTSB``/``PlanGuardrails/maxAcceptableTSB``
    /// — unlike ``raceDayTSB``, checked every day, not just race days: the direct freshness/fatigue
    /// signal (TSB = CTL − ATL), independent of whether the plan has any known phase (build,
    /// recovery, taper) to judge it against. Low form is a ``Severity/risk`` on a day with training and a ``Severity/warning``
    /// on a rest day or a day with only short recovery running; high form is a warning.
    case tsbBand
    /// A run longer than the longest run of the previous 28 days by more than
    /// ``PlanGuardrails/maxLongestRunIncreaseFraction``. A ``Severity/risk``.
    case longestRun
    /// A micro's share of planned time per intensity category or speed level against the target of
    /// its phase in ``TrainingParadigm/phaseMixes``/``TrainingParadigm/defaultMix`` (``IntensityMix``).
    /// A ``Severity/warning``.
    case intensityDistribution
    /// Two hard sessions (and long runs, when ``TrainingParadigm/spacesLongRunsAsHard`` is set)
    /// closer than ``TrainingParadigm/minDaysBetweenHardSessions``.
    /// A ``Severity/risk``.
    case hardSessionSpacing
    /// More hard sessions in a micro than ``TrainingParadigm/maxHardSessionsPerMicro`` allows for
    /// its length. A ``Severity/risk``.
    case hardSessionsPerMicro
    /// A planned run that doesn't fit the athlete's ``RunAvailability``; ``PlanFinding/subject`` says how.
    /// A ``Severity/warning``.
    case weekdayPreference
}
