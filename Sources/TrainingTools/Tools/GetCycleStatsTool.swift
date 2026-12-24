import Foundation
import TrainingCore

/// `get_cycle_stats`: the totals and fitness of a training cycle and of the cycles inside it (KIT-27).
///
/// Past days count what was done; days after today count what is planned, and the result says so.
public struct GetCycleStatsTool: TrainingTool {
    /// The cycle.
    public struct Input: ToolInput {
        /// The cycle's id from `list_cycles`; leave out for the current one.
        public var cycleID: String?

        public init(cycleID: String? = nil) {
            self.cycleID = cycleID
        }

        public static let example = Input(cycleID: "6F1C2E4A-9B7D-4C55-A1E0-3D2F8B9C1A70")
    }

    /// Totals for one sport.
    public struct SportTotals: Codable, Sendable, Equatable {
        public var sport: String
        public var distanceMeters: Double
        public var durationSeconds: Double
        /// Training load in TRIMP units.
        public var load: Double
        public var activityCount: Int
    }

    /// The change against an earlier cycle, as fractions: 0.1 is 10% more. A figure is left out when the earlier cycle had none.
    public struct Change: Codable, Sendable, Equatable {
        public var distanceFraction: Double?
        public var durationFraction: Double?
        public var loadFraction: Double?
    }

    /// Load and fitness over a cycle.
    public struct Fitness: Codable, Sendable, Equatable {
        public var ctlStart: Double
        public var ctlEnd: Double
        public var ctlGain: Double
        public var peakATL: Double
        public var minTSB: Double
        public var peakMonotony: Double?
        public var peakStrain: Double?
        /// How many of the cycle's days these cover.
        public var daysCovered: Int
    }

    /// One cycle.
    public struct Cycle: Codable, Sendable, Equatable {
        public var id: UUID
        /// `macro`, `meso` or `micro`.
        public var level: String
        public var phase: String
        /// For a micro: `build`, `recovery` or `taper`.
        public var loadRole: String?
        public var name: String
        /// The first and last day, `yyyy-MM-dd`, both included.
        public var from: String
        public var to: String
        /// Whether some of the totals are planned rather than done.
        public var includesPlanned: Bool
        public var activityCount: Int
        public var distanceMeters: Double
        public var durationSeconds: Double
        /// Training load in TRIMP units.
        public var load: Double
        public var longestActivitySeconds: Double
        public var longestActivityDistanceMeters: Double?
        /// The share of heart-rate time in zones 1 and 2, when there is any heart-rate time.
        public var easyShare: Double?
        /// Seconds in each heart-rate zone, zone 1 first; only on the cycles at the top of the result.
        public var secondsInHeartRateZone: [Double]?
        /// Only on the cycles at the top of the result.
        public var bySport: [SportTotals]?
        /// Against the previous cycle of the same level.
        public var changeVsPrevious: Change?
        /// A micro against the last earlier micro of the same phase and load role.
        public var changeVsSamePhase: Change?
        public var fitness: Fitness?
        /// The cycles inside this one, oldest first.
        public var children: [Cycle]
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        public var cycles: [Cycle]
        /// Whether the deepest levels were left out to keep the result small.
        public var truncated: Bool
        public var notes: [String]
    }

    public static let name = "get_cycle_stats"
    public static let description = """
        Totals and fitness of a training cycle of the active plan, with the same for every cycle inside it (a macro's mesos, a \
        meso's micros): distance, duration, load, activity count, longest activity, easy share, CTL at the start and end, peak \
        ATL, lowest TSB, and the change against the previous cycle of the same level (a micro also against the last one of the \
        same phase and load role). Without cycleID: the outermost cycle containing today, else the next one, else the last. \
        Past days count what was done, days after today what is planned. Use it, not your own sums.
        """
    public static let isMutating = false

    /// The most cycles returned; past it the deepest levels are left out.
    public static let maximumCycles = 80

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let zone = context.athlete.timeZone
        let cycles = try await context.stores.activeCycles(in: Date.distantPast...Date.distantFuture)
        let requested = try input.cycleID.map { text in
            guard let id = UUID(uuidString: text), cycles.contains(where: { $0.id == id }) else { throw UnknownCycle(text: text) }
            return id
        }
        guard let first = cycles.map(\.dateRange.lowerBound).min(), let last = cycles.map(\.dateRange.upperBound).max() else {
            return Output(cycles: [], truncated: false, notes: ["The active plan has no training cycles."])
        }
        // Whole days in the athlete's time zone, as the totals count them.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: last)) ?? last
        let span = calendar.startOfDay(for: first)...end.addingTimeInterval(-1)
        async let activities = context.stores.activityStore.activities(in: span)
        async let plans = context.stores.activePlannedActivities(in: span)
        async let workouts = context.stores.workoutStore.workouts()
        async let races = context.stores.raceStore.races(in: span)
        let metrics = try await ToolSeries.metrics(through: span, context: context)
        let roots = try await StatisticsCalculator().cycleStats(
            for: cycles, metrics: metrics, activities: activities, plans: plans, workouts: workouts, races: races,
            athlete: context.athlete, asOf: context.today)

        var notes = [
            "Load is TRIMP. Plans before today that were not done are missed and never counted.",
            "Planned distance and duration are estimated from the pace model, not from past runs.",
            "CTL is fitness (42-day average load), ATL fatigue (7-day), TSB form; days after today are projections.",
            "A change is left out when the earlier cycle had none of that figure.",
        ]
        let chosen: [CycleStats]
        if let requested {
            chosen = Self.find(requested, in: roots).map { [$0] } ?? []
        } else {
            let today = calendar.startOfDay(for: context.today)
            let current = roots.filter {
                calendar.startOfDay(for: $0.cycle.dateRange.lowerBound) <= today
                    && calendar.startOfDay(for: $0.cycle.dateRange.upperBound) >= today
            }
            if !current.isEmpty {
                chosen = current
            } else if let next = roots.first(where: { $0.cycle.dateRange.lowerBound > today }) {
                chosen = [next]
                notes.append("No cycle contains today; this is the next one.")
            } else {
                chosen = roots.max { $0.cycle.dateRange.upperBound < $1.cycle.dateRange.upperBound }.map { [$0] } ?? []
                notes.append("No cycle contains today; this is the last one.")
            }
        }

        var depth = 0
        while Self.count(chosen, depth: depth + 1) <= Self.maximumCycles, Self.count(chosen, depth: depth + 1) > Self.count(chosen, depth: depth) {
            depth += 1
        }
        let truncated = Self.count(chosen, depth: .max) > Self.count(chosen, depth: depth)
        if truncated { notes.append("The deepest cycles are left out: call again with the id of a cycle to see those inside it.") }
        let result = chosen.map { Self.cycle($0, depth: depth, detailed: true, zone: zone) }
        if Self.hasShortFitness(result, zone: zone) {
            notes.append(
                "The fitness series stops at the last activity or plan: where daysCovered is less than a cycle's days, ctlEnd and "
                    + "ctlGain are those of the days covered.")
        }
        return Output(cycles: result, truncated: truncated, notes: notes)
    }

    private static func hasShortFitness(_ cycles: [Cycle], zone: TimeZone) -> Bool {
        cycles.contains { cycle in
            if let fitness = cycle.fitness, let range = try? ToolDay.range(from: cycle.from, to: cycle.to, in: zone),
                fitness.daysCovered < ToolDay.dayCount(range, in: zone) {
                return true
            }
            return hasShortFitness(cycle.children, zone: zone)
        }
    }

    private static func find(_ id: UUID, in stats: [CycleStats]) -> CycleStats? {
        for item in stats {
            if item.id == id { return item }
            if let found = find(id, in: item.children) { return found }
        }
        return nil
    }

    /// How many cycles `stats` holds down to `depth` levels below them.
    private static func count(_ stats: [CycleStats], depth: Int) -> Int {
        stats.reduce(0) { $0 + 1 + (depth > 0 ? count($1.children, depth: depth - 1) : 0) }
    }

    private static func cycle(_ stats: CycleStats, depth: Int, detailed: Bool, zone: TimeZone) -> Cycle {
        let period = stats.period
        let zones = GetPeriodStatsTool.zoneSeconds(period.timeInZone)
        let total = zones.reduce(0, +)
        let sports = period.bySport.values
            .sorted { ToolSport.name($0.sport) < ToolSport.name($1.sport) }
            .map {
                SportTotals(
                    sport: ToolSport.name($0.sport), distanceMeters: rounded($0.distanceMeters, 0), durationSeconds: rounded($0.time, 0),
                    load: rounded($0.load, 1),
                    activityCount: $0.activityCount)
            }
        return Cycle(
            id: stats.id, level: ToolNames.snake(stats.cycle.level), phase: stats.cycle.phase.id,
            loadRole: stats.cycle.loadRole.map { ToolNames.snake($0) }, name: stats.cycle.name,
            from: ToolDay.string(stats.cycle.dateRange.lowerBound, in: zone),
            to: ToolDay.string(stats.cycle.dateRange.upperBound, in: zone),
            includesPlanned: period.isProjected, activityCount: period.activityCount, distanceMeters: rounded(period.totalDistanceMeters, 0),
            durationSeconds: rounded(period.totalTime, 0), load: rounded(period.totalLoad, 1),
            longestActivitySeconds: rounded(period.longestActivityTime, 0),
            longestActivityDistanceMeters: period.longestActivityDistanceMeters.map { rounded($0, 0) },
            easyShare: zones.count >= 5 && total > 0 ? rounded((zones[0] + zones[1]) / total, 3) : nil,
            secondsInHeartRateZone: detailed ? zones.map { rounded($0, 0) } : nil, bySport: detailed ? sports : nil,
            changeVsPrevious: period.delta.map { change($0, to: period) },
            changeVsSamePhase: stats.deltaVsSamePhase.map { change($0, to: period) },
            fitness: stats.fitness.map {
                Fitness(
                    ctlStart: rounded($0.ctlStart, 1), ctlEnd: rounded($0.ctlEnd, 1), ctlGain: rounded($0.ctlGain, 1),
                    peakATL: rounded($0.peakATL, 1), minTSB: rounded($0.minTSB, 1),
                    peakMonotony: $0.peakMonotony.map { rounded($0, 2) }, peakStrain: $0.peakStrain.map { rounded($0, 0) },
                    daysCovered: $0.daysCovered)
            },
            children: depth > 0 ? stats.children.map { cycle($0, depth: depth - 1, detailed: false, zone: zone) } : [])
    }

    /// ``PeriodDelta`` gives 0 for a change from nothing, which would read as "the same": those figures are left out. The
    /// earlier total is `current` less the absolute change.
    private static func change(_ delta: PeriodDelta, to current: PeriodStats) -> Change {
        func fraction(_ value: Double, earlier: Double) -> Double? { earlier > 1e-6 ? rounded(value, 3) : nil }
        return Change(
            distanceFraction: fraction(delta.distanceFraction, earlier: current.totalDistanceMeters - delta.distanceMeters),
            durationFraction: fraction(delta.timeFraction, earlier: current.totalTime - delta.time),
            loadFraction: fraction(delta.loadFraction, earlier: current.totalLoad - delta.load))
    }

    /// Full precision is noise to a model and makes a long plan's result too large.
    private static func rounded(_ value: Double, _ places: Int) -> Double {
        let scale = pow(10, Double(places))
        return (value * scale).rounded() / scale
    }

    struct UnknownCycle: Error, LocalizedError, Equatable {
        let text: String
        var errorDescription: String? { "'\(text)' is not a cycle of the active plan. Take the id from list_cycles." }
    }
}
