import Foundation
import TrainingCore

/// Where every mutating ``TrainingTool`` writes. Snapshotted from the committed ``StoreSet`` up
/// front, then mutated in isolation by the model's tool calls; nothing here reaches the real
/// stores until ``commit(to:expectedRevision:today:)``, which the app calls after the user reviews ``diff()``.
/// Committing is deliberately not a tool the model itself can call.
///
/// The draft either edits the current (active) plan, or, after ``startNewPlan(named:copyingCurrent:targetRaceID:today:)``,
/// is a new ``TrainingPlan`` that a commit makes the active one.
///
/// A non-LLM UI can use this too, for "try this change and see the curve" without any model
/// involved.
public actor PlanSandbox {
    /// The part of the sandbox that changes: what ``edit(_:)`` gives.
    public struct WorkingSet: Sendable, Equatable {
        /// The draft's planned workouts.
        public var plans: [PlannedActivity]
        /// The library workouts, the committed ones and those the draft made.
        public var workouts: [StructuredWorkout]
        /// The draft's cycles.
        public var cycles: [TrainingCycle]
    }

    /// The sandbox's working set of planned activities: starts as a snapshot of the active plan's and diverges as
    /// mutating tools change it.
    public var plans: [PlannedActivity] { working.plans }
    /// The sandbox's working set of library workouts.
    public var workouts: [StructuredWorkout] { working.workouts }
    /// The sandbox's working set of cycles.
    public var cycles: [TrainingCycle] { working.cycles }
    /// The plan a commit would create and activate, or `nil` while the draft edits the current plan.
    public private(set) var newPlan: TrainingPlan?
    /// Counts the changes to the draft, so a commit can tell whether it changed after it was reviewed.
    public private(set) var revision = 0

    private var working: WorkingSet
    private var baseline: WorkingSet
    /// The id of the plan that was active at the snapshot.
    private var baselinePlanID: UUID?
    /// The first day a new plan replaces, set with ``newPlan``.
    private var newPlanStart: Date?
    private var activities: [Activity]
    private var athlete: AthleteProfile
    private var races: [Race]
    private var range: ClosedRange<Date>
    /// Set while a commit runs, and for good once it succeeded or the sandbox was closed.
    private var isClosed = false

    /// Snapshots `stores` into a new sandbox.
    ///
    /// - Parameters:
    ///   - stores: The committed stores to snapshot. Completed activities are read once and
    ///     never mutated by the sandbox: only `plans`/`workouts`/`cycles` are part of the
    ///     working set a tool can change.
    ///   - range: The window to snapshot activities/plans/cycles over. Defaults to roughly a
    ///     year back (enough for a full macrocycle of CTL history to seed `simulate`'s warm-up)
    ///     through six months ahead, wide enough for most planning horizons without pulling an
    ///     athlete's entire multi-year history out of the store on every sandbox construction.
    ///     Pass a wider range explicitly if a tool genuinely needs it (e.g. season-long stats).
    ///   - races: Races to add to the series and to evaluate race-day TSB against; defaults to none. Their load is in
    ///     the simulated series from MVP5-149 on, so the findings after a race include its fatigue.
    /// - Throws: ``PlanSandboxError/missingAthleteProfile`` if `stores.athleteStore` has no
    ///   profile saved yet.
    public init(
        snapshotOf stores: StoreSet,
        range: ClosedRange<Date> = PlanSandbox.defaultSnapshotRange(),
        races: [Race] = []
    ) async throws {
        let snapshot = try await Self.snapshot(of: stores, range: range)
        working = snapshot.working
        baseline = snapshot.working
        baselinePlanID = snapshot.planID
        activities = snapshot.activities
        athlete = snapshot.athlete
        self.races = races
        self.range = range
    }

    private struct Snapshot {
        var working: WorkingSet
        var planID: UUID?
        var activities: [Activity]
        var athlete: AthleteProfile
    }

    private static func snapshot(of stores: StoreSet, range: ClosedRange<Date>) async throws -> Snapshot {
        guard let athlete = try await stores.athleteStore.athleteProfile() else {
            throw PlanSandboxError.missingAthleteProfile
        }

        async let plans = stores.activePlannedActivities(in: range)
        async let workouts = stores.workoutStore.workouts()
        async let cycles = stores.activeCycles(in: range)
        async let activities = stores.activityStore.activities(in: range)
        let planID = try await stores.trainingPlanStore?.trainingPlans().canonicalActivePlan?.id

        return try await Snapshot(
            working: WorkingSet(plans: plans, workouts: workouts, cycles: cycles),
            planID: planID, activities: activities, athlete: athlete)
    }

    /// Takes a fresh snapshot, unless a tool has changed anything (which a new snapshot would drop), a workout made but
    /// not yet planned included.
    ///
    /// - Parameters:
    ///   - stores: The committed stores.
    ///   - range: The window, as for ``init(snapshotOf:range:races:)``.
    ///   - races: The races, as for ``init(snapshotOf:range:races:)``.
    /// - Throws: As ``init(snapshotOf:range:races:)``.
    public func refreshIfUnchanged(from stores: StoreSet, range: ClosedRange<Date>, races: [Race]) async throws {
        guard isUntouched else { return }
        let before = revision
        let snapshot = try await Self.snapshot(of: stores, range: range)
        // An edit may have come in while the stores were read.
        guard revision == before, isUntouched else { return }
        working = snapshot.working
        baseline = snapshot.working
        baselinePlanID = snapshot.planID
        activities = snapshot.activities
        athlete = snapshot.athlete
        self.races = races
        self.range = range
    }

    /// Roughly one year back through six months ahead of `now`, the default `init(snapshotOf:)`
    /// snapshot window.
    public static func defaultSnapshotRange(now: Date = Date()) -> ClosedRange<Date> {
        let secondsPerDay: TimeInterval = 86400
        return now.addingTimeInterval(-365 * secondsPerDay)...now.addingTimeInterval(180 * secondsPerDay)
    }

    // MARK: Mutations

    /// Changes the working set in one step, so that tool calls running at the same time can't lose each other's
    /// changes. Nothing changes when `change` throws.
    ///
    /// - Parameter change: What to do with the working set.
    /// - Returns: What `change` returns.
    /// - Throws: ``PlanSandboxError/closed`` while or after the sandbox is committed or closed, or whatever `change`
    ///   throws.
    @discardableResult
    public func edit<Result: Sendable>(_ change: @Sendable (inout WorkingSet) throws -> Result) throws -> Result {
        guard !isClosed else { throw PlanSandboxError.closed }
        var changed = working
        let result = try change(&changed)
        if changed != working {
            working = changed
            revision += 1
        }
        return result
    }

    /// Replaces the sandbox's working set of plans.
    public func setPlans(_ plans: [PlannedActivity]) {
        _ = try? edit { $0.plans = plans }
    }

    /// Replaces the sandbox's working set of library workouts.
    public func setWorkouts(_ workouts: [StructuredWorkout]) {
        _ = try? edit { $0.workouts = workouts }
    }

    /// Replaces the sandbox's working set of cycles.
    public func setCycles(_ cycles: [TrainingCycle]) {
        _ = try? edit { $0.cycles = cycles }
    }

    /// Starts the draft over as a new training plan, dropping any earlier changes. The current plan stays as it is
    /// until the draft is committed, and as history after that.
    ///
    /// - Parameters:
    ///   - name: The new plan's name.
    ///   - copyingCurrent: Whether it starts with the current plan's workouts from `today` on that no activity has
    ///     completed, and its cycles; otherwise it starts empty.
    ///   - targetRaceID: The race it builds towards, if any.
    ///   - today: The first day the new plan replaces.
    /// - Throws: ``PlanSandboxError/closed``.
    public func startNewPlan(named name: String, copyingCurrent: Bool, targetRaceID: UUID? = nil, today: Date) throws {
        guard !isClosed else { throw PlanSandboxError.closed }
        let start = startOfDay(today)
        newPlan = TrainingPlan(name: name, status: .draft, targetRaceID: targetRaceID, createdDate: today)
        newPlanStart = start
        working = baseline
        working.plans = copyingCurrent ? replaceable(baseline.plans, from: start) : []
        working.cycles = copyingCurrent ? baseline.cycles : []
        revision += 1
    }

    // MARK: Simulation, diff, commit, reset

    /// Recomputes the fitness series and evaluation over the sandbox's current working set:
    /// the model's what-if loop.
    ///
    /// - Parameters:
    ///   - engine: Builds the projected `[FitnessMetrics]` from `activities`/`plans`/`workouts`.
    ///   - evaluator: Checks the projected series against guardrails.
    ///   - today: The boundary between actual and projected days; injected so a replayed
    ///     conversation in tests simulates against a fixed date rather than `Date()`.
    ///   - guardrails: Forwarded to `evaluator`; defaults to `PlanGuardrails`'s defaults.
    public func simulate(
        engine: some SeriesEngine,
        evaluator: PlanEvaluator,
        today: Date,
        guardrails: PlanGuardrails = PlanGuardrails()
    ) -> SimulationResult {
        let metrics = engine.metrics(
            activities: activities,
            plans: working.plans,
            workouts: working.workouts,
            races: races,
            athlete: athlete,
            today: today
        )
        let evaluation = evaluator.evaluate(metrics, races: races, cycles: working.cycles, guardrails: guardrails)
        return SimulationResult(metrics: metrics, evaluation: evaluation)
    }

    /// Whether there is anything to approve.
    public var hasChanges: Bool { !diff().isEmpty }

    private var isUntouched: Bool { working == baseline && newPlan == nil }

    /// The committed → sandbox summary, for the confirmation UI.
    public func diff() -> SandboxDiff {
        let basePlans = newPlanStart.map { replaceable(baseline.plans, from: $0) } ?? baseline.plans
        let scheduled = Set(working.plans.map(\.workoutID))
        let committed = Set(baseline.workouts.map(\.id))
        return SandboxDiff(
            plans: .init(baseline: basePlans, current: working.plans),
            workouts: .init(
                baseline: baseline.workouts,
                current: working.workouts.filter { committed.contains($0.id) || scheduled.contains($0.id) }),
            cycles: .init(baseline: baseline.cycles, current: working.cycles),
            newPlan: newPlan,
            revision: revision
        )
    }

    /// Writes the draft to `stores`. Only what the draft added, changed or removed is written.
    ///
    /// A draft that edits the current plan upserts and deletes its changes there; a planned workout or cycle that
    /// belongs to no training plan is put in the active one, if there is one. A new plan's draft is stored as a new
    /// ``TrainingPlan`` with copies (new ids) of its cycles and planned workouts, which is then made the active one; the
    /// old plan keeps everything, cancelled as of `today` if an activity completed one of its workouts and a draft
    /// otherwise, as `TrainingModel.save(_:asOf:)` does.
    ///
    /// The sandbox takes no more changes while this runs, and none after it succeeds.
    ///
    /// - Parameters:
    ///   - stores: The committed stores.
    ///   - expectedRevision: The ``SandboxDiff/revision`` the user reviewed, if they reviewed one.
    ///   - today: The day a replaced plan is cancelled on.
    /// - Throws: ``PlanSandboxError/changedSinceReview`` if the draft changed after `expectedRevision`,
    ///   ``PlanSandboxError/committedPlanChanged`` if what the draft changes or replaces was changed in the stores after
    ///   the snapshot, and ``TrainingPlanError/workoutIsCompleted(_:)`` if the draft removed a planned workout that an
    ///   activity has completed since the snapshot (that workout is history and is never deleted); all before anything
    ///   is written. Otherwise whatever the stores throw.
    public func commit(to stores: StoreSet, expectedRevision: Int? = nil, today: Date = Date()) async throws {
        guard !isClosed else { throw PlanSandboxError.closed }
        if let expectedRevision, expectedRevision != revision { throw PlanSandboxError.changedSinceReview }
        let diff = diff()
        let draft = working
        let baselinePlanID = baselinePlanID
        let cancelDate = startOfDay(today)
        let newPlanStart = newPlanStart
        let range = range
        isClosed = true
        do {
            try await check(diff, against: stores, planID: baselinePlanID, newPlanStart: newPlanStart, range: range)
            if let plan = diff.newPlan {
                try await create(plan, from: draft, adding: diff.workouts, in: stores, cancelingOn: cancelDate)
            } else {
                try await apply(diff, to: stores)
            }
        } catch {
            isClosed = false
            throw error
        }
    }

    private func check(
        _ diff: SandboxDiff, against stores: StoreSet, planID: UUID?, newPlanStart: Date?, range: ClosedRange<Date>
    ) async throws {
        for removed in diff.plans.removed where diff.newPlan == nil {
            if let stored = try await stores.planStore.plan(id: removed.id), stored.completedActivityID != nil {
                throw TrainingPlanError.workoutIsCompleted(removed.id)
            }
        }
        let activePlanID = try await stores.trainingPlanStore?.trainingPlans().canonicalActivePlan?.id
        guard activePlanID == planID else { throw PlanSandboxError.committedPlanChanged }

        if let newPlanStart {
            // The new plan replaces everything from its start on, so all of that must be what was reviewed.
            let now = try await replaceable(stores.activePlannedActivities(in: range), from: newPlanStart)
            guard Set(now) == Set(replaceable(baseline.plans, from: newPlanStart)) else {
                throw PlanSandboxError.committedPlanChanged
            }
        } else {
            for old in diff.plans.previous + diff.plans.removed {
                let stored = try await stores.planStore.plan(id: old.id)
                // A removed workout that is gone already is fine.
                if stored == nil, diff.plans.removed.contains(old) { continue }
                guard stored == old else { throw PlanSandboxError.committedPlanChanged }
            }
            let cycles = try await Dictionary(
                stores.cycleStore.cycles(in: range).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for old in diff.cycles.previous {
                guard cycles[old.id] == old else { throw PlanSandboxError.committedPlanChanged }
            }
            for old in diff.cycles.removed where cycles[old.id] != nil {
                guard cycles[old.id] == old else { throw PlanSandboxError.committedPlanChanged }
            }
        }
    }

    private func apply(_ diff: SandboxDiff, to stores: StoreSet) async throws {
        let activePlanID = try await stores.trainingPlanStore?.trainingPlans().canonicalActivePlan?.id
        let plans = (diff.plans.added + diff.plans.modified).map { plan in
            var plan = plan
            plan.planID = plan.planID ?? activePlanID
            return plan
        }
        let cycles = (diff.cycles.added + diff.cycles.modified).map { cycle in
            var cycle = cycle
            cycle.planID = cycle.planID ?? activePlanID
            return cycle
        }

        // Workouts first: the planned ones refer to them.
        let workouts = diff.workouts.added + diff.workouts.modified
        if !workouts.isEmpty { try await stores.workoutStore.upsert(workouts) }

        for removed in diff.plans.removed {
            try await stores.planStore.deletePlan(id: removed.id)
        }
        if !plans.isEmpty { try await stores.planStore.upsert(plans) }

        // Children before their parents, and before new cycles that would overlap them.
        for removed in diff.cycles.removed.sorted(by: { $0.level.depth > $1.level.depth }) {
            try await stores.cycleStore.deleteCycle(id: removed.id)
        }
        if !cycles.isEmpty { try await stores.cycleStore.upsert(cycles) }

        for removed in diff.workouts.removed {
            try await stores.workoutStore.deleteWorkout(id: removed.id)
        }
    }

    private func create(
        _ plan: TrainingPlan, from draft: WorkingSet, adding workouts: SandboxDiff.Change<StructuredWorkout>,
        in stores: StoreSet, cancelingOn cancelDate: Date
    ) async throws {
        guard let store = stores.trainingPlanStore else { throw TrainingPlanError.notConfigured }
        let cycleIDs = Dictionary(draft.cycles.map { ($0.id, UUID()) }, uniquingKeysWith: { first, _ in first })
        let cycles = draft.cycles.map { cycle in
            TrainingCycle(
                id: cycleIDs[cycle.id] ?? UUID(), level: cycle.level, phase: cycle.phase, loadRole: cycle.loadRole,
                name: cycle.name, dateRange: cycle.dateRange, parentID: cycle.parentID.flatMap { cycleIDs[$0] },
                targetRaceID: cycle.targetRaceID, planID: plan.id)
        }
        let plans = draft.plans.map { planned in
            PlannedActivity(
                workoutID: planned.workoutID, date: planned.date, expectedLoadOverride: planned.expectedLoadOverride,
                cycleID: planned.cycleID.flatMap { cycleIDs[$0] }, planID: plan.id, courseID: planned.courseID)
        }
        var stored = plan
        stored.macroCycleID = cycles.filter { $0.level == .macro }.min { $0.dateRange.lowerBound < $1.dateRange.lowerBound }?.id

        if !workouts.added.isEmpty { try await stores.workoutStore.upsert(workouts.added) }
        try await store.insertTrainingPlan(stored, cycles: cycles, plannedActivities: plans)

        var cancel: Date?
        if let current = try await store.trainingPlans().canonicalActivePlan, current.id != stored.id,
           try await stores.planStore.plans(in: Date.distantPast...Date.distantFuture)
               .contains(where: { $0.planID == current.id && $0.completedActivityID != nil }) {
            cancel = cancelDate
        }
        stored.status = .active
        try await store.upsertTrainingPlan(stored, cancelingActivePlanOn: cancel)
    }

    /// Discards every mutation, restoring the working set to the snapshot.
    public func reset() {
        guard !isClosed, working != baseline || newPlan != nil else { return }
        working = baseline
        newPlan = nil
        newPlanStart = nil
        revision += 1
    }

    /// Ends the sandbox: it takes no more changes and can't be committed.
    public func close() {
        isClosed = true
    }

    /// The planned workouts a new plan replaces.
    private func replaceable(_ plans: [PlannedActivity], from start: Date) -> [PlannedActivity] {
        plans.filter { $0.date >= start && $0.completedActivityID == nil }
    }

    private func startOfDay(_ date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = athlete.timeZone
        return calendar.startOfDay(for: date)
    }
}

extension CycleLevel {
    /// 0 for a macro-cycle, larger further down the tree.
    fileprivate var depth: Int {
        switch self {
        case .macro: 0
        case .meso: 1
        case .micro: 2
        }
    }
}

/// A failure of a ``PlanSandbox``.
public enum PlanSandboxError: Error, Sendable, Equatable, LocalizedError {
    case missingAthleteProfile
    /// The sandbox was committed or closed, or is being committed.
    case closed
    /// The draft changed after the user reviewed it.
    case changedSinceReview
    /// The committed plan changed after the draft was started.
    case committedPlanChanged

    public var errorDescription: String? {
        switch self {
        case .missingAthleteProfile: "There is no athlete profile."
        case .closed: "This draft is being approved or was closed, so it takes no more changes."
        case .changedSinceReview: "The draft changed after it was shown. Look at it again before approving."
        case .committedPlanChanged: "The plan changed after this draft was started. Discard the draft and have it made again."
        }
    }
}
