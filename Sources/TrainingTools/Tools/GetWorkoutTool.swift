import Foundation
import TrainingCore

/// `get_workout`: the steps of library workouts and of planned workouts (KIT-29).
///
/// A workout asked for more than once, for example because several planned workouts are that one, is returned once. By
/// default the tool shows what is approved, plus what only the draft has (a workout made with `create_workout`, a
/// planned workout the draft added); with `draft` it shows the draft, as `diff_sandbox` does.
public struct GetWorkoutTool: TrainingTool {
    /// What to read.
    public struct Input: ToolInput {
        /// Workout ids from `list_workouts`, `list_planned_activities`, `create_workout` or `diff_sandbox`.
        public var workoutIDs: [UUID]?
        /// Planned workout ids from `list_planned_activities` or `diff_sandbox`; their workouts are included.
        public var plannedIDs: [UUID]?
        /// Read the planned workouts as the draft has them; `false` when absent.
        public var draft: Bool?

        public init(workoutIDs: [UUID]? = nil, plannedIDs: [UUID]? = nil, draft: Bool? = nil) {
            self.workoutIDs = workoutIDs
            self.plannedIDs = plannedIDs
            self.draft = draft
        }

        public static let example = Input(
            workoutIDs: [UUID(uuidString: "00000000-0000-0000-0000-000000000001")!],
            plannedIDs: [UUID(uuidString: "00000000-0000-0000-0000-000000000002")!], draft: false)
    }

    /// How hard a step is. Only the fields of the kind of target are set; the names are those `create_workout` takes.
    public struct Target: Codable, Sendable, Equatable {
        /// A whole heart-rate zone, 1 to 5.
        public var heartRateZone: Int?
        /// A stretch of the zones as positions: `n.0` is the bottom of zone `n` and `n + 1` its top.
        public var heartRateZoneFrom: Double?
        public var heartRateZoneTo: Double?
        /// The heart rates of the target: given as such, or what the zones make of the zone (see ``Workout/zonesOn``).
        public var heartRateMinBPM: Double?
        public var heartRateMaxBPM: Double?
        /// The pace range in seconds per kilometre, the faster (smaller) end.
        public var paceFastSecondsPerKm: Double?
        /// The slower end of the pace range.
        public var paceSlowSecondsPerKm: Double?
        public var powerMinWatts: Double?
        public var powerMaxWatts: Double?
        /// Perceived effort, 1 to 10.
        public var rpe: Int?
        /// `true` when the intensity follows from the training phase and the race, and no zone is fixed.
        public var phaseIntensity: Bool?
    }

    /// One step. A step with neither `seconds` nor `meters` is open: it lasts until the athlete ends it.
    public struct Step: Codable, Sendable, Equatable {
        /// `warmup`, `work`, `recovery` or `cooldown`.
        public var kind: String
        public var seconds: Double?
        public var meters: Double?
        public var target: Target?
        /// A second target shown beside `target`, for example the pace that goes with a zone.
        public var companionTarget: Target?
    }

    /// Steps done `repetitions` times.
    public struct Block: Codable, Sendable, Equatable {
        public var repetitions: Int
        public var steps: [Step]
    }

    /// The value one parameter of the workout's template was given.
    public struct Parameter: Codable, Sendable, Equatable {
        public var key: String
        /// The parameter's name and unit (`seconds`, `meters` or `count`), `nil` when the template is gone.
        public var name: String?
        public var unit: String?
        public var value: Double
    }

    /// A workout with its steps.
    public struct Workout: Codable, Sendable, Equatable {
        public var id: UUID
        public var name: String
        public var sport: String
        public var purpose: String
        public var sessionType: String?
        /// `true` for a workout the draft made that is not in the library.
        public var inDraft: Bool?
        /// Set when the heart rates are not those of today's zones: the first planned day asked for that has these.
        /// The planned workouts that go with this entry carry the same value.
        public var zonesOn: String?
        /// The sum of the steps that have a duration, repetitions counted; `nil` when none has.
        public var totalTimedSeconds: Double?
        /// The sum of the steps that have a distance, repetitions counted; `nil` when none has.
        public var totalDistanceMeters: Double?
        /// The template's parameter values the workout was made with, when it was made from a template.
        public var parameters: [Parameter]?
        public var blocks: [Block]
        /// The estimate were it done today; only for workouts asked for by id.
        public var estimate: SessionEstimate?
    }

    /// A planned workout asked for by id; its steps are in `workouts` under `workoutID`.
    public struct Planned: Codable, Sendable, Equatable {
        public var id: UUID
        /// The day it is planned for, `yyyy-MM-dd`.
        public var date: String
        public var workoutID: UUID
        /// `true` when this is the draft's version.
        public var inDraft: Bool?
        /// Set with ``Workout/zonesOn``, when the zones on this day give other heart rates than today's.
        public var zonesOn: String?
        /// The expected distance, duration and load on that day.
        public var estimate: SessionEstimate?
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        public var planned: [Planned]
        public var workouts: [Workout]
        /// The ids asked for, and the workouts of planned ones, that were not found.
        public var missing: [UUID]
    }

    public static let name = "get_workout"
    public static let description = """
        The steps of workouts: blocks with repetitions, each step's kind, duration or distance (neither means open) and target, \
        the template parameter values, and an estimate of distance, duration and load (for planned ids on the planned entry, \
        for workout ids on the workout, as if done today). Give workoutIDs, plannedIDs or both, at most 30 ids in one call; a workout used \
        several times is returned once. Heart rates of zone targets are those of the zones on the planned day (today for workoutIDs); where they differ from \
        today's, the planned workout and its entry in workouts carry the same zonesOn. Pass draft true to read \
        planned workouts as the draft has them.
        """
    public static let isMutating = false

    /// The most ids one call takes.
    public static let maximumIDs = 30

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let workoutIDs = input.workoutIDs ?? []
        let plannedIDs = input.plannedIDs ?? []
        guard (1...Self.maximumIDs).contains(workoutIDs.count + plannedIDs.count) else {
            throw DraftRefused("Give 1 to \(Self.maximumIDs) ids in workoutIDs and plannedIDs together.")
        }
        let draft = input.draft ?? false
        let zone = context.athlete.timeZone
        var missing: [UUID] = []
        var found: [(plan: PlannedActivity, fromDraft: Bool)] = []

        let diff = await context.sandbox.diff()
        let draftPlans = draft ? await context.sandbox.plans : diff.plans.added
        let draftByID = Dictionary(draftPlans.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let removed = Set(diff.plans.removed.map(\.id))
        for id in plannedIDs.unique() {
            if draft, let plan = draftByID[id] {
                found.append((plan, true))
            } else if draft, removed.contains(id) {
                missing.append(id)
            } else if let plan = try await approved(id, context) {
                // In the draft's view this is one the draft leaves alone but did not snapshot, for example an old one.
                found.append((plan, false))
            } else if let plan = draftByID[id] {
                found.append((plan, true))
            } else {
                missing.append(id)
            }
        }

        let made = await context.sandbox.draftMadeWorkouts
        let drafted = draft ? await context.sandbox.workouts : made
        let draftedByID = Dictionary(drafted.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let madeIDs = Set(made.map(\.id))
        var templates = BuiltInWorkoutTemplates.all
        templates += try await context.stores.templateStore?.templates() ?? []

        var library: [UUID: StructuredWorkout] = [:]
        for id in (workoutIDs + found.map(\.plan.workoutID)).unique() {
            var workout = draft ? draftedByID[id] : nil
            if workout == nil { workout = try await context.stores.workoutStore.workout(id: id) }
            if workout == nil { workout = draftedByID[id] }
            if let workout { library[id] = workout } else { missing.append(id) }
        }

        var workouts: [Workout] = []
        let estimator = try await SessionEstimator(context)
        // Adds the workout as its zone targets read on `date`, once for each different outcome.
        func add(_ id: UUID, on date: Date) -> String? {
            guard let source = library[id] else { return nil }
            var item = Self.workout(source, on: date, templates: templates, athlete: context.athlete)
            item.inDraft = madeIDs.contains(id) ? true : nil
            if let same = workouts.first(where: { $0.id == id && $0.blocks == item.blocks }) { return same.zonesOn }
            let today = Self.workout(source, on: context.today, templates: templates, athlete: context.athlete)
            if item.blocks != today.blocks { item.zonesOn = ToolDay.string(date, in: zone) }
            workouts.append(item)
            return item.zonesOn
        }
        for id in workoutIDs {
            _ = add(id, on: context.today)
            if let source = library[id], let index = workouts.firstIndex(where: { $0.id == id }) {
                workouts[index].estimate = estimator.estimate(source, on: context.today)
            }
        }
        let planned = found.map { plan, fromDraft in
            Planned(
                id: plan.id, date: ToolDay.string(plan.date, in: zone), workoutID: plan.workoutID,
                inDraft: fromDraft ? true : nil, zonesOn: add(plan.workoutID, on: plan.date),
                estimate: library[plan.workoutID].map {
                    estimator.estimate($0, on: plan.date, loadOverride: plan.expectedLoadOverride, excluding: plan.completedActivityID)
                })
        }
        return Output(planned: planned, workouts: workouts, missing: missing)
    }

    /// The planned workout as `list_planned_activities` would list it: in the active plan, or completed.
    private func approved(_ id: UUID, _ context: ToolContext) async throws -> PlannedActivity? {
        guard let plan = try await context.stores.planStore.plan(id: id) else { return nil }
        return try await context.stores.activePlannedActivities(in: plan.date...plan.date).first { $0.id == id }
    }

    private static func workout(
        _ workout: StructuredWorkout, on date: Date, templates: [WorkoutTemplate], athlete: AthleteProfile
    ) -> Workout {
        // Zone targets become heart rates the same way as when a workout is sent to the watch.
        let resolved = StepTargetResolver.resolveBPM(workout, on: date, athlete: athlete).workout
        let blocks = zip(workout.blocks, resolved.blocks).map { block, converted in
            Block(
                repetitions: block.repetitions,
                steps: zip(block.steps, converted.steps).map { step, converted in
                    var target = step.target.map(Self.target)
                    if case .heartRateRange(let low, let high) = converted.target {
                        target?.heartRateMinBPM = rounded(low)
                        target?.heartRateMaxBPM = rounded(high)
                    }
                    var seconds: Double?
                    var meters: Double?
                    switch step.goal {
                    case .time(let value): seconds = rounded(value)
                    case .distance(let value): meters = rounded(value)
                    case .open: break
                    }
                    return Step(
                        kind: ToolNames.snake(step.kind), seconds: seconds, meters: meters, target: target,
                        companionTarget: step.companionTarget.map(Self.target))
                })
        }
        func total(_ value: (Step) -> Double?) -> Double? {
            let values = blocks.flatMap { block in block.steps.compactMap(value).map { $0 * Double(block.repetitions) } }
            return values.isEmpty ? nil : rounded(values.reduce(0, +))
        }
        return Workout(
            id: workout.id, name: workout.name, sport: ToolSport.name(workout.sport), purpose: ToolNames.snake(workout.purpose),
            sessionType: workout.sessionType.map { ToolNames.snake($0) }, totalTimedSeconds: total(\.seconds),
            totalDistanceMeters: total(\.meters), parameters: parameters(of: workout, templates: templates), blocks: blocks)
    }

    /// In the template's order; any the template no longer declares come after, by key.
    private static func parameters(of workout: StructuredWorkout, templates: [WorkoutTemplate]) -> [Parameter]? {
        guard let values = workout.parameterValues, !values.isEmpty else { return nil }
        let declared = templates.first { $0.id == workout.templateID }?.parameters ?? []
        var result = declared.compactMap { parameter in
            values[parameter.key].map {
                Parameter(key: parameter.key, name: parameter.name, unit: unitName(parameter.unit), value: rounded($0))
            }
        }
        let known = Set(result.map(\.key))
        result += values.filter { !known.contains($0.key) }
            .sorted { $0.key < $1.key }
            .map { Parameter(key: $0.key, value: rounded($0.value)) }
        return result
    }

    /// The unit of the stored value: a duration is edited in minutes but stored in seconds.
    private static func unitName(_ unit: ParameterUnit) -> String {
        switch unit {
        case .minutes: "seconds"
        case .meters: "meters"
        case .count: "count"
        }
    }

    private static func target(_ target: IntensityTarget) -> Target {
        var result = Target()
        switch target {
        case .heartRateZone(let zone):
            result.heartRateZone = zone
        case .heartRateZoneRange(let positions):
            result.heartRateZoneFrom = rounded(positions.lowerBound)
            result.heartRateZoneTo = rounded(positions.upperBound)
        case .phaseIntensity:
            result.phaseIntensity = true
        case .heartRateRange(let low, let high):
            result.heartRateMinBPM = rounded(low)
            result.heartRateMaxBPM = rounded(high)
        case .pace(let range):
            result.paceFastSecondsPerKm = rounded(range.lowerBound)
            result.paceSlowSecondsPerKm = rounded(range.upperBound)
        case .power(let range):
            result.powerMinWatts = rounded(range.lowerBound)
            result.powerMaxWatts = rounded(range.upperBound)
        case .rpe(let effort):
            result.rpe = effort
        }
        return result
    }

    /// Two decimals: enough for a zone position, and no long tails from computed paces.
    private static func rounded(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }
}

extension Array where Element: Hashable {
    /// The elements without repeats, in their order.
    fileprivate func unique() -> [Element] {
        var seen: Set<Element> = []
        return filter { seen.insert($0).inserted }
    }
}
