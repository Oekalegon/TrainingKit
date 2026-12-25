import Foundation

/// What a training cycle added up to, with the same for the cycles inside it (design doc §10.3).
///
/// Computed by ``StatisticsCalculator/cycleStats(for:metrics:activities:plans:workouts:races:athlete:asOf:)``.
public struct CycleStats: Identifiable, Sendable, Hashable {
    /// The cycle.
    public let cycle: TrainingCycle
    /// The totals over the cycle's days. ``PeriodStats/delta`` compares with the previous cycle of the same level, and is
    /// `nil` for the first one.
    public let period: PeriodStats
    /// A micro-cycle's change against the last earlier micro of the same phase and load role, so a recovery week is compared
    /// with a recovery week; `nil` for other levels and when there is none.
    public let deltaVsSamePhase: PeriodDelta?
    /// The load and fitness over the cycle; `nil` when the fitness series has none of its days.
    public let fitness: CycleFitness?
    /// The cycles inside this one, oldest first: a macro's mesos, a meso's micros.
    public let children: [CycleStats]

    /// The cycle's id.
    public var id: UUID { cycle.id }

    /// Creates the statistics of a cycle.
    public init(
        cycle: TrainingCycle, period: PeriodStats, deltaVsSamePhase: PeriodDelta?, fitness: CycleFitness?, children: [CycleStats]
    ) {
        self.cycle = cycle
        self.period = period
        self.deltaVsSamePhase = deltaVsSamePhase
        self.fitness = fitness
        self.children = children
    }
}

/// The load and fitness over one cycle, from the daily ``FitnessMetrics`` series.
public struct CycleFitness: Sendable, Hashable {
    /// CTL going into the cycle: the day before it, or its first day when the series starts there.
    public let ctlStart: Double
    /// CTL at the end of the last day the series has.
    public let ctlEnd: Double
    /// The change in CTL over the cycle.
    public var ctlGain: Double { ctlEnd - ctlStart }
    /// The highest ATL of a day.
    public let peakATL: Double
    /// The highest monotony of a day; `nil` when it is undefined on every day.
    public let peakMonotony: Double?
    /// The highest strain of a day; `nil` when it is undefined on every day.
    public let peakStrain: Double?
    /// The lowest TSB of a day.
    public let minTSB: Double
    /// The mean TSB over the days.
    public let meanTSB: Double
    /// The TSB of the last day the series has: the form going into that day.
    public let endTSB: Double
    /// How many days fall in each ``TSBZone``; a zone with no day has no entry.
    public let daysInTSBZone: [TSBZone: Int]
    /// Whether a micro's form matches its load role; `nil` for macro and meso cycles, when the series doesn't have the
    /// day that is judged, and while the series is still warming up on that day.
    public let formCheck: CycleFormCheck?
    /// This cycle's load divided by the load of the previous cycle of the same level; `nil` when there is none or it was 0.
    public let loadVsPreviousSibling: Double?
    /// How many of the cycle's days the series has; fewer than the cycle's days when it starts later or ends earlier.
    public let daysCovered: Int

    /// Creates a cycle's load and fitness.
    public init(
        ctlStart: Double, ctlEnd: Double, peakATL: Double, peakMonotony: Double?, peakStrain: Double?, minTSB: Double,
        meanTSB: Double, endTSB: Double, daysInTSBZone: [TSBZone: Int], formCheck: CycleFormCheck?,
        loadVsPreviousSibling: Double?, daysCovered: Int
    ) {
        self.ctlStart = ctlStart
        self.ctlEnd = ctlEnd
        self.peakATL = peakATL
        self.peakMonotony = peakMonotony
        self.peakStrain = peakStrain
        self.minTSB = minTSB
        self.meanTSB = meanTSB
        self.endTSB = endTSB
        self.daysInTSBZone = daysInTSBZone
        self.formCheck = formCheck
        self.loadVsPreviousSibling = loadVsPreviousSibling
        self.daysCovered = daysCovered
    }
}

/// A micro's form against what its load role asks for (``MicroLoadRole/targetTSBZone``).
public struct CycleFormCheck: Sendable, Hashable {
    /// The day judged: the micro's last day, or race day for a taper (or race) micro with a race in it.
    public let day: Date
    /// The TSB of that day.
    public let tsb: Double
    /// The zone the load role asks for.
    public let aimedZone: TSBZone
    /// The zone ``tsb`` is in.
    public let reachedZone: TSBZone
    /// Whether the form is in the zone the role asks for.
    public var matches: Bool { aimedZone == reachedZone }

    /// Creates a form check.
    public init(day: Date, tsb: Double, aimedZone: TSBZone, reachedZone: TSBZone) {
        self.day = day
        self.tsb = tsb
        self.aimedZone = aimedZone
        self.reachedZone = reachedZone
    }
}

extension StatisticsCalculator {
    /// The statistics of `cycles`, nested by ``TrainingCycle/parentID``.
    ///
    /// Each cycle's totals are those of
    /// ``periodStats(activities:plans:workouts:races:athlete:range:asOf:previous:paceHistory:)`` over its days, so past days
    /// count what was done and later days what is planned. The previous cycle of a comparison is the one of the same level
    /// and plan that starts last before it, whichever parent it sits in, so the first micro of a meso still compares with the
    /// week before. Only cycles in `cycles` are compared: pass the whole plan's.
    ///
    /// - Parameters:
    ///   - cycles: The cycles of one or more plans.
    ///   - metrics: The daily fitness series over the cycles, with the day before the first.
    ///   - activities: Completed activities over the cycles.
    ///   - plans: Planned activities over the cycles.
    ///   - workouts: The library workouts `plans` reference.
    ///   - races: Races to project like planned activities. A taper micro's form is checked on the day of a race in it.
    ///   - athlete: Supplies the time zone and zone settings.
    ///   - today: The boundary between done and planned days.
    ///   - guardrails: Where the ``TSBZone`` boundaries come from, as for ``PlanEvaluator``.
    /// - Returns: The cycles with no parent among `cycles`, oldest first, each with its descendants.
    public func cycleStats(
        for cycles: [TrainingCycle],
        metrics: [FitnessMetrics],
        activities: [Activity],
        plans: [PlannedActivity],
        workouts: [StructuredWorkout],
        races: [Race] = [],
        athlete: AthleteProfile,
        asOf today: Date,
        guardrails: PlanGuardrails = PlanGuardrails()
    ) -> [CycleStats] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = athlete.timeZone
        let ordered = cycles.sorted {
            ($0.dateRange.lowerBound, $0.dateRange.upperBound, $0.id.uuidString)
                < ($1.dateRange.lowerBound, $1.dateRange.upperBound, $1.id.uuidString)
        }
        let days = metrics.sorted { $0.day < $1.day }
        let raceDays = races.map { calendar.startOfDay(for: $0.date) }

        var periods: [UUID: PeriodStats] = [:]
        var samePhase: [UUID: PeriodDelta] = [:]
        var loadRatios: [UUID: Double] = [:]
        var previousByLevel: [String: PeriodStats] = [:]
        var previousMicroByPhase: [String: PeriodStats] = [:]
        for cycle in ordered {
            let level = "\(cycle.planID?.uuidString ?? "")|\(cycle.level)"
            let previous = previousByLevel[level]
            let period = periodStats(
                activities: activities, plans: plans, workouts: workouts, races: races, athlete: athlete, range: cycle.dateRange,
                asOf: today, previous: previous)
            periods[cycle.id] = period
            previousByLevel[level] = period
            if let previous, previous.totalLoad > 0 { loadRatios[cycle.id] = period.totalLoad / previous.totalLoad }
            guard cycle.level == .micro else { continue }
            let phase = "\(level)|\(cycle.phase.id)|\(String(describing: cycle.loadRole))"
            if let last = previousMicroByPhase[phase] { samePhase[cycle.id] = PeriodDelta.delta(from: last, to: period) }
            previousMicroByPhase[phase] = period
        }

        let ids = Set(ordered.map(\.id))
        let childrenByParent = Dictionary(grouping: ordered.filter { $0.parentID.map(ids.contains) ?? false }) { $0.parentID! }

        func stats(_ cycle: TrainingCycle) -> CycleStats? {
            guard let period = periods[cycle.id] else { return nil }
            return CycleStats(
                cycle: cycle, period: period, deltaVsSamePhase: samePhase[cycle.id],
                fitness: Self.fitness(
                    of: cycle, in: days, raceDays: raceDays, guardrails: guardrails, loadVsPreviousSibling: loadRatios[cycle.id],
                    calendar: calendar),
                children: (childrenByParent[cycle.id] ?? []).compactMap(stats))
        }
        return ordered.filter { !($0.parentID.map(ids.contains) ?? false) }.compactMap(stats)
    }

    private static func fitness(
        of cycle: TrainingCycle, in days: [FitnessMetrics], raceDays: [Date], guardrails: PlanGuardrails,
        loadVsPreviousSibling: Double?, calendar: Calendar
    ) -> CycleFitness? {
        let range = cycle.dateRange
        let first = calendar.startOfDay(for: range.lowerBound)
        let last = calendar.startOfDay(for: range.upperBound)
        let inside = days.filter { $0.day >= first && $0.day <= last }
        guard let start = inside.first, let end = inside.last else { return nil }
        let before = days.last { $0.day < first }
        let formCheck = cycle.loadRole.flatMap { role -> CycleFormCheck? in
            let day = role.formCheckDay(in: first...last, raceDays: raceDays, calendar: calendar)
            guard let judged = inside.first(where: { $0.day == day }), !judged.isWarmingUp else { return nil }
            return CycleFormCheck(
                day: day, tsb: judged.tsb, aimedZone: role.targetTSBZone, reachedZone: judged.tsbZone(guardrails: guardrails))
        }
        return CycleFitness(
            ctlStart: before?.ctl ?? start.ctl,
            ctlEnd: end.ctl,
            peakATL: inside.map(\.atl).max() ?? end.atl,
            peakMonotony: inside.map(\.monotony).filter(\.isFinite).max(),
            peakStrain: inside.map(\.strain).filter(\.isFinite).max(),
            minTSB: inside.map(\.tsb).min() ?? end.tsb,
            meanTSB: inside.map(\.tsb).reduce(0, +) / Double(inside.count),
            endTSB: end.tsb,
            daysInTSBZone: inside.reduce(into: [:]) { $0[$1.tsbZone(guardrails: guardrails), default: 0] += 1 },
            formCheck: formCheck,
            loadVsPreviousSibling: loadVsPreviousSibling,
            daysCovered: inside.count)
    }
}
