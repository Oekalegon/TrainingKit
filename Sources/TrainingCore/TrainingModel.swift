import Foundation

/// The observable facade the app builds its UI on: owns the current activities/plans/workouts/
/// cycles/metrics, and keeps them in sync with the stores.
///
/// `importActivities(from:)` lives in a separate extension, ``TrainingModel/importActivities(from:asOf:)``.
///
/// `cycleStats`/`evaluation` (design doc §3.3) aren't implemented yet — they depend on
/// ``TrainingCore``'s periodisation-statistics and plan-evaluator work, none of which exist yet.
/// They'll be added as small, additive extensions once those land.
@Observable
@MainActor
public final class TrainingModel {
    public internal(set) var activities: [Activity] = []
    public internal(set) var plans: [PlannedActivity] = []
    public private(set) var workouts: [StructuredWorkout] = []
    public internal(set) var cycles: [TrainingCycle] = []
    public internal(set) var races: [Race] = []
    /// Every training plan, active or not (MVP5-124); empty without a ``StoreSet/trainingPlanStore``.
    /// ``plans`` and ``cycles`` hold only what belongs to the active plan (and what belongs to none).
    public internal(set) var trainingPlans: [TrainingPlan] = []
    /// Whether unassigned workouts and cycles were moved into a plan since this model was created.
    var didAdoptUnassigned = false
    /// When ``updateGradeCostFit(asOf:)`` last tried a fit, made or not (IOS-189): kept in memory, so a refresh that finds
    /// too few runs doesn't read twelve weeks of runs with samples again after every import. Tried again after a relaunch.
    var lastGradeCostAttempt: Date?
    /// Every goal, as of the last ``load(in:asOf:)`` or goal change: goals have no date, so they aren't
    /// limited to the loaded range. Empty when the ``StoreSet`` has no ``GoalStore``.
    public private(set) var goals: [Goal] = []
    /// The athlete's own workout templates (MVP2-140), as of the last ``load(in:asOf:)`` or template
    /// change, in no guaranteed order. The built-in ones (``BuiltInWorkoutTemplates``) aren't stored,
    /// so they aren't here. Includes archived templates (``WorkoutTemplate/isArchived``), which a caller
    /// offering templates should leave out. Empty when the ``StoreSet`` has no ``WorkoutTemplateStore``.
    public internal(set) var templates: [WorkoutTemplate] = []
    /// The athlete's shoes (IOS-145), retired ones included, by name.
    public internal(set) var shoes: [Shoe] = []
    /// The athlete's courses (IOS-156) without their points, by name. Empty when the ``StoreSet`` has no
    /// ``CourseStore``.
    public internal(set) var courses: [CourseSummary] = []
    /// The default course of each template that has one (TRN-55), by the template's id. A course may not be on this
    /// device yet. Empty when the ``StoreSet`` has no ``CourseStore``.
    public internal(set) var templateCourseDefaults: [UUID: UUID] = [:]
    /// The default test segment of each template that has one (TRN-67), by the template's id; as
    /// ``templateCourseDefaults``.
    public internal(set) var templateTestSegments: [UUID: UUID] = [:]
    public private(set) var metrics: [FitnessMetrics] = []
    /// Advice on activities in ``activities`` whose ``Activity/dateRange``s overlap or sit close
    /// together — see ``ActivityOverlapChecker/findOverlaps(in:thresholds:)``. Recomputed on every
    /// access rather than cached; the checker sorts and prunes internally so this stays proportional
    /// to how many activities are actually near each other rather than the full pair count, but a
    /// caller re-reading this from a SwiftUI `body` every frame over a very large loaded range
    /// should still consider caching it themselves.
    ///
    /// Pairs the athlete dismissed (``dismissOverlap(_:_:)``, IOS-121) are left out.
    public var overlapAdvice: [ActivityOverlapAdvice] {
        let advice = ActivityOverlapChecker.findOverlaps(in: activities)
        guard !dismissedOverlaps.isEmpty else { return advice }
        let byID = Dictionary(activities.map { ($0.id, $0) }) { first, _ in first }
        return advice.filter { pair in
            guard let first = byID[pair.first], let second = byID[pair.second] else { return true }
            return !dismissedOverlaps.contains(DismissedOverlap(first, second))
        }
    }

    /// The overlap warnings the athlete dismissed (IOS-121), which ``overlapAdvice`` leaves out. Read by
    /// ``load(in:asOf:)``.
    public internal(set) var dismissedOverlaps: Set<DismissedOverlap> = []
    /// Whether an ``ActivityImporting`` run (e.g. HealthKit) has ever completed successfully for
    /// this athlete, independent of `activities.isEmpty` — set from ``AthleteStore/importAnchor()``
    /// by ``load(in:asOf:)``, and never cleared once true by ``importActivities(from:asOf:)``.
    ///
    /// `activities.isEmpty` only reflects whichever range those two last loaded, so an athlete who
    /// connected and imported months ago but has no activity in the currently displayed range
    /// would otherwise look indistinguishable from one who never connected at all. Callers
    /// building a first-run "connect" prompt (design doc §2.1) should gate on this instead.
    ///
    /// Deliberately monotonic within a session: an ``ActivityImporting`` conformer is allowed to
    /// return a `nil` ``ImportResult/anchor`` (e.g. one that doesn't support incremental import),
    /// which would otherwise read back as "never imported" on the very next `load(in:)` even
    /// though an import just completed. `load(in:)` still re-derives this from the persisted
    /// anchor on every call, so a `false` from a genuinely never-connected athlete is unaffected —
    /// only a same-session `true` survives a later `nil`-anchor import.
    public internal(set) var hasEverImportedActivities = false

    /// Automatic activity-to-plan matches made this session that had a close runner-up, for the
    /// athlete to confirm or correct (see ``PlanMatchAmbiguity``). Cleared for an activity once it's
    /// manually linked or unlinked. In-memory only: not persisted, so it starts empty after a relaunch.
    public internal(set) var planMatchAmbiguities: [PlanMatchAmbiguity] = []
    /// The athlete's recent activities as pace evidence for forecasting planned workouts (MVP2-35,
    /// MVP2-111); pass it to ``StatisticsCalculator``'s projections and period statistics. Empty
    /// until ``refreshPaceHistory(in:gapThresholdSeconds:)`` has read the store.
    public internal(set) var paceHistory: PaceHistory = .empty
    /// Counts ``refreshPaceHistory(in:gapThresholdSeconds:)`` calls, so a refresh that finishes
    /// after a newer one started doesn't overwrite the newer result.
    @ObservationIgnored
    var paceHistoryRefreshCount = 0
    /// The refined planned-load estimator built from the stores, kept until a ``recompute(asOf:)``
    /// that follows a change (see ``loadRefinedEstimator()``); `epoch` is the invalidation count it was
    /// started under.
    @ObservationIgnored
    var refinedEstimatorBuild: (epoch: Int, task: Task<any PlannedLoadEstimator, Error>)?
    /// Bumped by every invalidation, so a build that was running when something changed isn't kept.
    @ObservationIgnored
    var refinedEstimatorEpoch = 0
    /// How many times the refined estimator was built from the stores, for tests of the cache.
    @ObservationIgnored
    var refinedEstimatorBuildCount = 0
    /// The athlete this model reflects: the profile passed to `init`, then whatever
    /// ``updateAthlete(asOf:_:)`` last saved.
    ///
    /// Change it only through ``updateAthlete(asOf:_:)``, which saves through `AthleteStore`, runs
    /// in the same queue as imports, and recomputes. The setter is internal so a host app can't
    /// assign it directly: that would skip the save and could overwrite a concurrent update (see
    /// MVP2-101 in the design doc).
    ///
    /// When a ``StoreSet/fitnessMetricsCacheStore`` is configured, reassigning this marks the
    /// persisted cache dirty (see ``recompute(asOf:)``): a newly *added*
    /// ``AthleteProfile/heartRateZoneHistory`` entry (a fresh `effectiveDate` not present before)
    /// invalidates only from its earliest new `effectiveDate` forward (since
    /// ``AthleteProfile/heartRateZoneSettings(asOf:)`` only ever looks backward from an activity's
    /// date, a zone change can't affect anything earlier). Editing an existing entry in place
    /// (same `effectiveDate`, different bpm values), removing one, or changing `sex`, the pace
    /// history, `timeZone` or `weekStartsOn` isn't date-scoped the same way, so it conservatively
    /// invalidates the entire cache instead. Changing anything else (`name`, `mainSport`,
    /// `dateOfBirth`, `heightCentimeters`, `usesHealthKitRestingHeartRate`, `avatarImageData`) doesn't touch the cache: none
    /// of them feeds the series, so a rename or a new picture must not rebuild the whole history.
    public internal(set) var athlete: AthleteProfile {
        didSet {
            guard athlete != oldValue else { return }
            // Only what feeds the series counts; see the property's doc comment.
            guard athlete.sex != oldValue.sex || athlete.paceHistory != oldValue.paceHistory
                || athlete.timeZone != oldValue.timeZone || athlete.weekStartsOn != oldValue.weekStartsOn
                || athlete.heartRateZoneHistory != oldValue.heartRateZoneHistory
            else { return }
            let oldDates = Set(oldValue.heartRateZoneHistory.map(\.effectiveDate))
            let changedDates = athlete.heartRateZoneHistory
                .map(\.effectiveDate)
                .filter { !oldDates.contains($0) }
            let invalidateFrom: Date
            if let earliestZoneChange = changedDates.min(),
                athlete.sex == oldValue.sex, athlete.paceModel == oldValue.paceModel,
                athlete.timeZone == oldValue.timeZone, athlete.weekStartsOn == oldValue.weekStartsOn {
                invalidateFrom = earliestZoneChange
            } else {
                invalidateFrom = .distantPast
            }
            pendingCacheInvalidation = min(pendingCacheInvalidation ?? .distantFuture, invalidateFrom)
        }
    }
    /// EWMA time constants and monotony window used by ``recompute(asOf:)``.
    ///
    /// Reassigning this always fully invalidates the persisted cache (if configured) — the time
    /// constants and monotony window aren't date-scoped, so any change reshapes every cached day's
    /// CTL/ATL/TSB/monotony/strain.
    public var parameters: LoadModelParameters {
        didSet {
            guard parameters != oldValue else { return }
            pendingCacheInvalidation = min(pendingCacheInvalidation ?? .distantFuture, .distantPast)
        }
    }

    /// Public so a caller that needs the underlying stores directly (e.g. `PlanSandbox`, to
    /// snapshot a what-if simulation) can get them without this model growing a bespoke pass-through
    /// for every store-level operation it doesn't otherwise need itself.
    /// The thresholds behind ``intensity(of:)-(Activity)`` and ``intensity(of:)-(PlannedActivity)``.
    ///
    /// Changing them takes effect on the next call; nothing is cached, so unlike ``parameters``
    /// they don't invalidate ``metrics``.
    public var intensityParameters: IntensityClassifierParameters

    public let stores: StoreSet
    let estimator: any PlannedLoadEstimator
    let calculators: [any LoadCalculator]
    var loadedRange: ClosedRange<Date>?
    /// Set by ``athlete``'s/``parameters``'s `didSet` when a ``StoreSet/fitnessMetricsCacheStore``
    /// is configured; consumed and cleared by ``recompute(asOf:)``, which is what every existing
    /// mutator already calls right after changing either property. Stashed here (not written to
    /// the store immediately) because `didSet` can't `await`, and `TrainingModel` being
    /// `@MainActor` makes this synchronous stash-then-consume safe from races.
    private var pendingCacheInvalidation: Date?
    /// The most recently scheduled ``importActivities(from:asOf:)``/``resyncActivities(from:asOf:)``
    /// run, if one hasn't finished yet. Chained (not replaced) by each new call so imports always
    /// execute one at a time — see the doc comment on ``importActivities(from:asOf:)`` for why.
    var pendingImport: Task<Void, Error>?
    /// The most recently scheduled ``recompute(asOf:)`` run, if one hasn't finished yet. Chained
    /// (not replaced) by each new call, the same way ``TrainingModel/pendingImport`` chains
    /// `importActivities(from:)`/`resyncActivities(from:)` calls, and for the same reason: without
    /// it, two overlapping recomputes (e.g. one triggered by `add(_ plan:)`, another by an import
    /// finishing at nearly the same moment) could both read the fitness-metrics cache's dirty
    /// watermark before either has cleared it, race on `upsert`-ing the same recomputed days, or
    /// have the second's `clearDirtyWatermark()` drop an invalidation the first was still working
    /// through. Deliberately a *separate* chain from ``pendingImport``, not the same one: every
    /// import already calls `recompute(asOf:)` itself at its tail, and reusing `pendingImport` here
    /// would make that call wait on its own still-in-flight import task — a guaranteed deadlock.
    private var pendingRecompute: Task<Void, Never>?
    /// Bumped by every ``markCacheDirty(from:)``. A recompute remembers the value it started
    /// with and only clears the cache's dirty watermark when it is unchanged: an import (which runs
    /// on its own queue, not ``pendingRecompute``'s) can mark the cache dirty at any point while a
    /// recompute is mid-flight, and clearing the watermark afterwards would silently drop that
    /// invalidation. Comparing watermark *values* wouldn't catch it either, since `markDirty` only
    /// ever lowers the watermark and a later or equal day leaves it unchanged.
    private var cacheInvalidationEpoch = 0

    /// Creates a training model.
    ///
    /// - Parameters:
    ///   - stores: Where activities/plans/workouts/cycles/races/goals/the athlete profile are persisted.
    ///   - athlete: The athlete this model reflects.
    ///   - parameters: EWMA time constants and monotony window; defaults to the standard values.
    ///   - intensityParameters: The thresholds for classifying intensity; defaults to the standard values.
    ///   - estimator: Estimates load for planned activities; defaults to ``TRIMPPlanEstimator``.
    ///   - calculators: Tried in order per activity; defaults to
    ///     ``ExponentialTRIMPCalculator``/``DurationRPECalculator``.
    public init(
        stores: StoreSet,
        athlete: AthleteProfile,
        parameters: LoadModelParameters = LoadModelParameters(),
        intensityParameters: IntensityClassifierParameters = IntensityClassifierParameters(),
        estimator: any PlannedLoadEstimator = TRIMPPlanEstimator(),
        calculators: [any LoadCalculator] = [ExponentialTRIMPCalculator(), ImportedLoadCalculator(), DurationRPECalculator()]
    ) {
        self.stores = stores
        self.athlete = athlete
        self.parameters = parameters
        self.intensityParameters = intensityParameters
        self.estimator = estimator
        self.calculators = calculators
    }

    /// Fetches activities/plans/cycles in `range` and the full workout library from the stores,
    /// then recomputes. Call once at startup, and again if the visible range changes.
    ///
    /// Fetches into locals first and only assigns once all four succeed, so a failure partway
    /// through (e.g. the plan fetch throwing after the activity fetch already succeeded) leaves
    /// this model exactly as it was before the call, rather than a mix of the old and new range.
    public func load(in range: ClosedRange<Date>, asOf today: Date = .now) async throws {
        await adoptUnassignedIntoActivePlan(asOf: today)
        let newActivities = try await stores.activityStore.activities(in: range)
        let newDismissedOverlaps = try await stores.activityStore.dismissedOverlaps()
        let newPlans = try await stores.activePlannedActivities(in: range)
        let newWorkouts = try await stores.workoutStore.workouts()
        let newCycles = try await stores.activeCycles(in: range)
        let newRaces = try await stores.raceStore.races(in: range)
        let newGoals = try await stores.goalStore?.goals() ?? []
        let newTemplates = try await stores.templateStore?.templates() ?? []
        let newTrainingPlans = try await stores.trainingPlanStore?.trainingPlans() ?? []
        let newShoes = try await sortedShoes()
        let newCourses = try await sortedCourses()
        let newTemplateCourseDefaults = try await stores.courseStore?.templateCourseDefaults() ?? [:]
        let newTemplateTestSegments = try await stores.courseStore?.templateTestSegments() ?? [:]
        let newHasEverImportedActivities = try await stores.athleteStore.importAnchor() != nil

        activities = newActivities
        dismissedOverlaps = newDismissedOverlaps
        plans = newPlans
        workouts = newWorkouts
        cycles = newCycles
        races = newRaces
        goals = newGoals
        templates = newTemplates
        shoes = newShoes
        courses = newCourses
        templateCourseDefaults = newTemplateCourseDefaults
        templateTestSegments = newTemplateTestSegments
        trainingPlans = newTrainingPlans
        hasEverImportedActivities = newHasEverImportedActivities
        loadedRange = range
        await recompute(asOf: today)
    }

    /// Upserts `plan` into ``PlanStore``, reloads plans and the workout library from the store,
    /// and recomputes.
    ///
    /// If ``load(in:asOf:)`` hasn't been called yet, this falls back to a range covering just
    /// `plan.date` (and adopts it as the loaded range) rather than silently skipping the reload —
    /// without this, the plan would persist to the store but `plans`/`metrics` would never reflect
    /// it, with no error to signal anything was skipped.
    public func add(_ plan: PlannedActivity, asOf today: Date = .now) async throws {
        try await stores.planStore.upsert(try await assigningToActivePlan([plan], asOf: today))
        let range = loadedRange ?? (plan.date...plan.date)
        plans = try await stores.activePlannedActivities(in: range)
        // Always refreshed (not just when never loaded): recompute needs `workouts` to resolve
        // `plan.workoutID`, and the workout `plan` references might not be in the cached array yet.
        workouts = try await stores.workoutStore.workouts()
        loadedRange = range
        await recompute(asOf: today)
    }

    /// Sets the notes of the planned activity with id `id`, or takes them off with `nil` or blank text (KIT-37), and
    /// reloads ``plans``. Nothing else of the plan changes, so the series isn't recomputed. A completed workout's
    /// notes can be changed too. A no-op if `id` doesn't exist in the store.
    ///
    /// - Parameters:
    ///   - notes: The instructions for the day; stored as ``PlannedActivity/normalizedNotes(_:)`` gives them.
    ///   - id: The planned activity.
    /// - Throws: Whatever the stores throw.
    public func setNotes(_ notes: String?, forPlan id: UUID) async throws {
        let notes = PlannedActivity.normalizedNotes(notes)
        guard var plan = try await stores.planStore.plan(id: id), plan.notes != notes else { return }
        plan.notes = notes
        try await stores.planStore.upsert([plan])
        if let loadedRange {
            plans = try await stores.activePlannedActivities(in: loadedRange)
        }
    }

    /// Removes the library workout with id `id` if no plan in the store references it, reloads
    /// ``workouts`` and recomputes (MVP2-41) — the cleanup after a plan is repointed at a freshly
    /// instantiated copy of its workout, so the old one doesn't linger unreferenced.
    ///
    /// Checks the *whole* plan store (`Date.distantPast...Date.distantFuture`), not ``plans``, which
    /// only covers ``loadedRange``: a workout still scheduled by a plan outside the loaded window
    /// must not be deleted out from under it.
    ///
    /// - Parameters:
    ///   - id: The workout to remove.
    ///   - today: Passed through to ``recompute(asOf:)``.
    /// - Returns: `true` if the workout was removed, `false` if some plan still references it.
    @discardableResult
    public func deleteWorkoutIfUnreferenced(id: UUID, asOf today: Date = .now) async throws -> Bool {
        let allPlans = try await stores.planStore.plans(in: Date.distantPast...Date.distantFuture)
        guard !allPlans.contains(where: { $0.workoutID == id }) else { return false }
        try await stores.workoutStore.deleteWorkout(id: id)
        workouts = try await stores.workoutStore.workouts()
        await recompute(asOf: today)
        return true
    }

    /// Removes the planned activity with id `id`, reloads ``plans`` and recomputes (MVP2-38).
    ///
    /// Only the plan goes: the ``StructuredWorkout`` it scheduled stays in the library, since other
    /// plans may reference it (and a plan-less workout is a consistent state). A no-op, other than the
    /// reload and recompute, if `id` doesn't exist in the store.
    ///
    /// Nothing is removed from WorkoutKit from here — that's the caller's job
    /// (`TrainingWorkoutKit`'s `WorkoutKitBridge.unschedule(_:)`), since Core has no WorkoutKit dependency.
    /// Lives in this file rather than an extension because ``plans``' setter is `private`.
    ///
    /// A planned workout that an activity completed is history and is never deleted: this throws
    /// ``TrainingPlanError/workoutIsCompleted(_:)`` and changes nothing. Unlink the activity first
    /// (``unlinkActivity(id:asOf:)``) if the match was wrong.
    ///
    /// - Parameters:
    ///   - id: The plan to remove.
    ///   - today: Passed through to ``recompute(asOf:)``.
    /// - Throws: ``TrainingPlanError/workoutIsCompleted(_:)`` as described, or whatever the stores throw.
    public func deletePlan(id: UUID, asOf today: Date = .now) async throws {
        if let existing = try await stores.planStore.plan(id: id), existing.completedActivityID != nil {
            throw TrainingPlanError.workoutIsCompleted(id)
        }
        // Defensive: an activity that still names this plan (a link the plan side lost) is freed too.
        try await releaseActivity(heldBy: id)
        try await stores.planStore.deletePlan(id: id)
        if let loadedRange {
            plans = try await stores.activePlannedActivities(in: loadedRange)
        }
        await recompute(asOf: today)
    }

    /// Upserts `workout` into ``WorkoutLibraryStore``, reloads the workout library, and recomputes
    /// — e.g. after instantiating a ``WorkoutTemplate`` for a planned workout, or correcting an
    /// existing library workout already referenced by one or more ``PlannedActivity`` entries.
    ///
    /// Always recomputes, even though a brand-new, not-yet-scheduled workout can't itself affect
    /// `metrics`: `upsert` replaces an existing workout matched by id just as readily as it inserts
    /// a new one, and a correction to a workout's blocks changes the TRIMP estimate
    /// `DailyLoadSeries` derives for every day already scheduling it — skipping the recompute for
    /// that case would leave `metrics` silently stale until some unrelated call happened to trigger
    /// one.
    public func add(_ workout: StructuredWorkout, asOf today: Date = .now) async throws {
        try await stores.workoutStore.upsert([workout])
        workouts = try await stores.workoutStore.workouts()
        await recompute(asOf: today)
    }

    /// Upserts `newCycles` into ``CycleStore``, reloads cycles from the store, and recomputes.
    ///
    /// If `load(in:asOf:)` hasn't been called yet, this falls back to a range covering the union
    /// of `newCycles`' date ranges (and adopts it as the loaded range), for the same reason as the
    /// `PlannedActivity` overload of `add` above.
    public func add(_ newCycles: [TrainingCycle], asOf today: Date = .now) async throws {
        try await stores.cycleStore.upsert(try await assigningToActivePlan(newCycles, asOf: today))
        let range = loadedRange ?? Self.union(of: newCycles.map(\.dateRange), fallback: today)
        cycles = try await stores.activeCycles(in: range)
        loadedRange = range
        await recompute(asOf: today)
    }

    /// Sets the notes of the cycle with id `id`, or takes them off with `nil` or blank text (KIT-38), and reloads
    /// ``cycles``. Nothing else of the cycle changes, so the series isn't recomputed. A no-op if `id` doesn't exist in
    /// the store.
    ///
    /// - Parameters:
    ///   - notes: Why the cycle is shaped as it is; stored as ``TrainingCycle/normalizedNotes(_:)`` gives them.
    ///   - id: The cycle, of any level and of any plan.
    /// - Throws: Whatever the stores throw.
    public func setNotes(_ notes: String?, forCycle id: UUID) async throws {
        let notes = TrainingCycle.normalizedNotes(notes)
        guard var cycle = try await stores.cycleStore.cycle(id: id), cycle.notes != notes else { return }
        cycle.notes = notes
        try await stores.cycleStore.upsert([cycle])
        if let loadedRange {
            cycles = try await stores.activeCycles(in: loadedRange)
        }
    }

    /// Upserts `race` into ``RaceStore``, reloads races from the store, and recomputes.
    ///
    /// If `load(in:asOf:)` hasn't been called yet, this falls back to a range covering just
    /// `race.date` (and adopts it as the loaded range), for the same reason as the
    /// `PlannedActivity` overload of `add` above. Always recomputes: a race on or after `today` adds
    /// its load to ``metrics`` (see ``DailyLoadSeries``).
    public func add(_ race: Race, asOf today: Date = .now) async throws {
        try await stores.raceStore.upsert([race])
        let range = loadedRange ?? (race.date...race.date)
        races = try await stores.raceStore.races(in: range)
        loadedRange = range
        await recompute(asOf: today)
    }

    /// Removes the race with id `id`, reloads ``races`` and recomputes. A no-op, other than the
    /// reload and recompute, if `id` doesn't exist in the store.
    ///
    /// - Parameters:
    ///   - id: The race to remove.
    ///   - today: Passed through to ``recompute(asOf:)``.
    public func deleteRace(id: UUID, asOf today: Date = .now) async throws {
        try await stores.raceStore.deleteRace(id: id)
        if let loadedRange {
            races = try await stores.raceStore.races(in: loadedRange)
        }
        await recompute(asOf: today)
    }

    /// Upserts `goal` into ``GoalStore`` and reloads ``goals``. Nothing is recomputed: no metric
    /// depends on goals.
    ///
    /// - Throws: ``GoalStoreError/notConfigured`` if the ``StoreSet`` has no ``GoalStore``, or whatever
    ///   the store throws.
    public func add(_ goal: Goal) async throws {
        guard let goalStore = stores.goalStore else { throw GoalStoreError.notConfigured }
        try await goalStore.upsert([goal])
        goals = try await goalStore.goals()
    }

    /// Removes the goal with id `id` and reloads ``goals``. A no-op, other than the reload, if `id`
    /// doesn't exist in the store.
    ///
    /// - Throws: ``GoalStoreError/notConfigured`` if the ``StoreSet`` has no ``GoalStore``, or whatever
    ///   the store throws.
    public func deleteGoal(id: UUID) async throws {
        guard let goalStore = stores.goalStore else { throw GoalStoreError.notConfigured }
        try await goalStore.deleteGoal(id: id)
        goals = try await goalStore.goals()
    }

    /// Upserts `template` into ``WorkoutTemplateStore`` and reloads ``templates``. Plans already made
    /// from the template keep the workouts they were instantiated into, so ``plans`` and ``workouts``
    /// aren't reloaded and nothing is recomputed.
    ///
    /// - Throws: ``WorkoutTemplateStoreError/notConfigured`` if the ``StoreSet`` has no
    ///   ``WorkoutTemplateStore``, or whatever the store throws.
    public func add(_ template: WorkoutTemplate) async throws {
        guard let templateStore = stores.templateStore else { throw WorkoutTemplateStoreError.notConfigured }
        try await templateStore.upsert([template])
        templates = try await templateStore.templates()
    }

    /// Removes the template with id `id` and reloads ``templates``.
    ///
    /// A template that a plan's workout was made from is archived instead (MVP2-142): kept, with
    /// ``WorkoutTemplate/archivedDate`` set, so those plans can still open its parameters and an export
    /// can still name it. Every plan counts, past or upcoming. One no plan uses is deleted. Deleting an
    /// archived template again leaves it archived; an id that doesn't exist is a no-op.
    ///
    /// - Parameter today: Stamped as the archive date; injected for the same determinism reason as
    ///   ``load(in:asOf:)``.
    /// - Returns: What happened to the template.
    /// - Throws: ``WorkoutTemplateStoreError/notConfigured`` if the ``StoreSet`` has no
    ///   ``WorkoutTemplateStore``, or whatever the stores throw.
    @discardableResult
    public func deleteTemplate(id: UUID, asOf today: Date = .now) async throws -> TemplateRemoval {
        guard let templateStore = stores.templateStore else { throw WorkoutTemplateStoreError.notConfigured }
        var removal = TemplateRemoval.deleted
        if var template = try await templateStore.template(id: id) {
            if template.isArchived {
                removal = .archived
            } else if try await isUsedByAPlan(templateID: id) {
                template.archivedDate = today
                try await templateStore.upsert([template])
                removal = .archived
            } else {
                try await templateStore.deleteTemplate(id: id)
                if templateCourseDefaults[id] != nil {
                    try await setDefaultCourse(nil, forTemplate: id, asOf: today)
                }
                if templateTestSegments[id] != nil {
                    try await setDefaultTestSegment(nil, forTemplate: id, asOf: today)
                }
            }
        }
        templates = try await templateStore.templates()
        return removal
    }

    /// Whether any plan, on any day, uses a workout made from the template with this id.
    private func isUsedByAPlan(templateID: UUID) async throws -> Bool {
        let workoutIDs = Set(try await stores.workoutStore.workouts().filter { $0.templateID == templateID }.map(\.id))
        guard !workoutIDs.isEmpty else { return false }
        let plans = try await stores.planStore.plans(in: Date.distantPast...Date.distantFuture)
        return plans.contains { workoutIDs.contains($0.workoutID) }
    }

    /// Rebuilds ``metrics``.
    ///
    /// `today` is injected, never read from `Date()` internally, for the same determinism reason
    /// as ``DailyLoadSeries``. The actual series/metrics computation runs off the main actor.
    ///
    /// Without a ``StoreSet/fitnessMetricsCacheStore``, this recomputes the full daily series from
    /// `activities`/`plans`/`workouts` every time, exactly as before this cache existed. With one
    /// configured, it instead recomputes only the "dirty tail" — from any pending invalidation
    /// (see ``athlete``/``parameters``) or wherever the cache last left off, seeded from the last
    /// cached day — persists newly-final (`day < today`) results, and assembles ``metrics`` for
    /// `loadedRange` from cached rows plus the freshly computed, never-persisted volatile tail
    /// (`today` and any projected/future day).
    ///
    /// Serialized against any other in-flight `recompute(asOf:)` call via ``pendingRecompute``, for
    /// the same TOCTOU reason ``importActivities(from:asOf:)`` serializes against
    /// ``pendingImport``: without it, two overlapping recomputes could both read
    /// ``pendingCacheInvalidation``/the cache's dirty watermark before either has cleared it, and
    /// the second's completion could drop an invalidation the first was still working through.
    public func recompute(asOf today: Date = .now) async {
        await recompute(asOf: today, refinedEstimatorIsCurrent: false)
    }

    /// ``recompute(asOf:)``, optionally keeping the refined estimator it built last time.
    ///
    /// - Parameters:
    ///   - today: Passed through to ``recompute(asOf:)``.
    ///   - refinedEstimatorIsCurrent: `true` only when nothing the estimator is built from (the
    ///     activities, plans, workouts or athlete) changed since it was built: an import that found
    ///     nothing new, for instance, where rebuilding it only repeats the work (MVP2-161).
    func recompute(asOf today: Date, refinedEstimatorIsCurrent: Bool) async {
        let previous = pendingRecompute
        let task = Task {
            await previous?.value
            await self.performRecompute(asOf: today, refinedEstimatorIsCurrent: refinedEstimatorIsCurrent)
        }
        pendingRecompute = task
        await task.value
    }

    private func performRecompute(asOf today: Date, refinedEstimatorIsCurrent: Bool) async {
        // Everything that changes the activities, plans, workouts or athlete recomputes, so this is where
        // the kept refined estimator goes stale; the build below is shared with a host app's next call.
        if !refinedEstimatorIsCurrent { invalidateRefinedEstimator() }
        let estimator = await refinedEstimator()
        guard let cache = stores.fitnessMetricsCacheStore else {
            metrics = await Self.buildMetricsWithoutCache(
                activities: activities,
                plans: plans,
                publishRange: loadedRange ?? (today...today),
                workouts: workouts,
                races: races,
                estimator: estimator,
                calculators: calculators,
                athlete: athlete,
                parameters: parameters,
                today: today,
                courseEstimates: { @MainActor [weak self] plans, races in
                    await self?.courseEstimates(for: plans, races: races, asOf: today) ?? [:]
                }
            )
            return
        }

        if let pending = pendingCacheInvalidation {
            try? await cache.markDirty(from: pending)
            pendingCacheInvalidation = nil
        }

        func build() async -> [FitnessMetrics] {
            let epoch = cacheInvalidationEpoch
            return await Self.buildMetricsWithCache(
                cache: cache,
                stores: stores,
                publishRange: loadedRange ?? (today...today),
                workouts: workouts,
                estimator: estimator,
                calculators: calculators,
                athlete: athlete,
                parameters: parameters,
                today: today,
                mayClearWatermark: { @MainActor [weak self] in self?.cacheInvalidationEpoch == epoch },
                courseEstimates: { @MainActor [weak self] plans, races in
                    await self?.courseEstimates(for: plans, races: races, asOf: today) ?? [:]
                }
            )
        }

        var built = await build()
        // Self-heal: a cached row that doesn't follow from the day before it (or a hole between two
        // cached days) was written by an older, buggy recompute — or lost an invalidation — and
        // would otherwise stay wrong for good, since cached days are never recomputed on their own.
        // One repair pass, from the last day that still agrees with what precedes it.
        if let broken = Self.firstInconsistentDay(in: built, parameters: parameters, timeZone: athlete.timeZone) {
            await markCacheDirty(from: broken)
            built = await build()
        }
        metrics = built
    }

    /// The first day from which the series stops following the CTL/ATL recurrence, if any: the
    /// earlier day of the first pair of consecutive published days where the later one's CTL/ATL
    /// isn't what the earlier one's plus the later one's own load gives, or the last day before a
    /// hole in the series. `nil` for a consistent series.
    ///
    /// Published days come from cached rows (written once the day is final) followed by a freshly
    /// computed tail seeded from the last cached row, so a consistent cache gives a series where
    /// every day follows from the one before. Pairs spanning a warm-up restart can't occur here:
    /// a restart only happens at the start of the whole series.
    nonisolated static func firstInconsistentDay(
        in metrics: [FitnessMetrics], parameters: LoadModelParameters, timeZone: TimeZone
    ) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let ordered = metrics.sorted { $0.day < $1.day }
        for (previous, next) in zip(ordered, ordered.dropFirst()) {
            if previous.day == next.day { continue }
            guard calendar.date(byAdding: .day, value: 1, to: previous.day) == next.day else {
                return previous.day
            }
            let expectedCTL = previous.ctl + (next.load - previous.ctl) / parameters.ctlTimeConstantDays
            let expectedATL = previous.atl + (next.load - previous.atl) / parameters.atlTimeConstantDays
            let tolerance = 1e-6
            if abs(next.ctl - expectedCTL) > tolerance * max(1, abs(expectedCTL))
                || abs(next.atl - expectedATL) > tolerance * max(1, abs(expectedATL)) {
                return previous.day
            }
        }
        return nil
    }


    /// Marks the fitness-metrics cache dirty from `date` forward, if a cache is configured, and
    /// notes the invalidation for any recompute that is already in flight (see
    /// ``cacheInvalidationEpoch``). Every cache invalidation other than the `athlete`/`parameters`
    /// stash goes through here.
    func markCacheDirty(from date: Date) async {
        guard let cache = stores.fitnessMetricsCacheStore else { return }
        cacheInvalidationEpoch += 1
        try? await cache.markDirty(from: date)
    }

    /// The smallest range covering every range in `ranges`, or `fallback...fallback` if `ranges`
    /// is empty.
    static func union(of ranges: [ClosedRange<Date>], fallback: Date) -> ClosedRange<Date> {
        guard let first = ranges.first else { return fallback...fallback }
        return ranges.dropFirst().reduce(first) { partial, range in
            min(partial.lowerBound, range.lowerBound)...max(partial.upperBound, range.upperBound)
        }
    }

    /// Pure computation extracted so it runs off the main actor: calling a `nonisolated async`
    /// function from `@MainActor` code dispatches it onto the cooperative thread pool rather than
    /// running inline on the main actor's executor.
    ///
    /// The no-cache path: recomputes the entire series from `activities`/`plans` every call,
    /// unseeded — exactly ``recompute(asOf:)``'s behavior before the persisted cache existed.
    ///
    /// `publishRange` only pads the *tail*: ``DailyLoadSeries/days(activities:plans:workouts:races:estimator:calculators:athlete:today:courseEstimates:)``
    /// already spans back to the earliest activity/plan (or `today`, whichever is earlier) on its
    /// own, but stops at the latest activity/plan (or `today`, whichever is *later*) — a
    /// `publishRange` extending further into the future than the last planned activity would
    /// otherwise leave those trailing days missing from `metrics` entirely rather than present with
    /// zero load. See ``paddedForward(_:through:calendar:)``.
    nonisolated static func buildMetricsWithoutCache(
        activities: [Activity],
        plans: [PlannedActivity],
        publishRange: ClosedRange<Date>,
        workouts: [StructuredWorkout],
        races: [Race] = [],
        estimator: any PlannedLoadEstimator,
        calculators: [any LoadCalculator],
        athlete: AthleteProfile,
        parameters: LoadModelParameters,
        today: Date,
        courseEstimates: @MainActor ([PlannedActivity], [Race]) async -> [UUID: CourseEstimate] = { _, _ in [:] }
    ) async -> [FitnessMetrics] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = athlete.timeZone

        var days = DailyLoadSeries().days(
            activities: activities,
            plans: plans,
            workouts: workouts,
            races: races,
            estimator: estimator,
            calculators: calculators,
            athlete: athlete,
            today: today,
            courseEstimates: await courseEstimates(plans, races)
        )
        days = paddedForward(days, through: publishRange.upperBound, calendar: calendar)
        return FitnessMetricsCalculator().metrics(for: days, parameters: parameters, seed: nil)
    }

    /// Appends zero-load, projected days to `days` from the day after its last entry through
    /// the calendar day containing `upperBound`, inclusive — a no-op if `days` is already empty or
    /// already reaches that day. Shared by both `buildMetrics*` paths so a `publishRange`-like upper
    /// bound extending past the last real activity/plan doesn't silently truncate the published
    /// series instead of zero-filling it.
    ///
    /// `upperBound` is day-aligned internally (via `calendar.startOfDay(for:)`) rather than compared
    /// raw: every `DayLoad`/`FitnessMetrics.day` in this system is a startOfDay-aligned Date, but
    /// `upperBound` (e.g. `publishRange.upperBound`) is a caller-supplied instant that's rarely
    /// exactly midnight — comparing against it raw would overshoot by one extra day whenever it
    /// falls after midnight on its own calendar day.
    private nonisolated static func paddedForward(
        _ days: [DayLoad], through upperBound: Date, calendar: Calendar
    ) -> [DayLoad] {
        let targetDay = calendar.startOfDay(for: upperBound)
        guard var day = days.last?.day, day < targetDay else { return days }
        var result = days
        while day < targetDay {
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
            result.append(DayLoad(day: day, load: 0, isProjected: true))
        }
        return result
    }

    /// The cache-aware path, used by ``recompute(asOf:)`` when a
    /// ``StoreSet/fitnessMetricsCacheStore`` is configured.
    ///
    /// Recomputes only from `effectiveFetchFrom` forward (clamped to never exceed `today`/
    /// `publishRange`'s upper bound) — the cache's dirty watermark if one is pending (a full,
    /// `.distantPast` invalidation wipes the cache first, so a change that shifts every `day`
    /// boundary, like a timezone change, can't leave stale rows behind under old boundaries, then
    /// still only recomputes from the wiped cache's own former earliest day forward, not the
    /// literal epoch; any other watermark is lowered to the day after the newest cached row if it
    /// lies beyond it, so the seed is always the day immediately before the recompute starts and
    /// no uncached day is skipped, and an empty cache always bootstraps), else the day after
    /// whatever's already cached (clamped to `today`, so an
    /// already-caught-up cache only ever recomputes the volatile today/future tail), else the Unix
    /// epoch if the cache is empty (the one true full-history bootstrap, which only ever happens
    /// once). Fetches activities/plans for that range directly from `stores` — never from
    /// `TrainingModel.activities`/`.plans`, which may
    /// only be a UI-driven subset — seeds CTL/ATL and the monotony window from the cache, computes
    /// forward, persists whatever's newly final (`day < today`), and assembles the result for
    /// `publishRange` from cached rows plus the fresh tail.
    nonisolated static func buildMetricsWithCache(
        cache: any FitnessMetricsCacheStore,
        stores: StoreSet,
        publishRange: ClosedRange<Date>,
        workouts: [StructuredWorkout],
        estimator: any PlannedLoadEstimator,
        calculators: [any LoadCalculator],
        athlete: AthleteProfile,
        parameters: LoadModelParameters,
        today: Date,
        mayClearWatermark: @MainActor () -> Bool,
        courseEstimates: @MainActor ([PlannedActivity], [Race]) async -> [UUID: CourseEstimate] = { _, _ in [:] }
    ) async -> [FitnessMetrics] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = athlete.timeZone
        let todayStart = calendar.startOfDay(for: today)
        let bootstrapSentinel = Date(timeIntervalSince1970: 0)

        let watermark = try? await cache.dirtyWatermark()
        // A blanket full-invalidate (`athlete`/`parameters`'s `didSet` uses `.distantPast` to mean
        // "recompute everything cached") needs the cache wiped outright rather than reusing
        // `upsert`'s replace-by-day matching to overwrite it in place: `upsert` matches purely on
        // the `FitnessMetrics.day` Date value, which is computed with `athlete.timeZone` at write
        // time. A timezone change is exactly one of the things that triggers this `.distantPast`
        // path, and it shifts every future `day` value relative to the old rows — `upsert` would
        // then insert alongside the stale rows instead of replacing them, leaving orphaned,
        // wrong-boundary duplicates behind. The actual delete is deferred to below, alongside the
        // rest of this function's cache writes, and only runs once the activity fetch has
        // succeeded — see the `cacheWriteBlocked` guard there: deleting eagerly here, before
        // knowing whether the fetch that's about to compute a replacement even succeeds, would
        // leave the cache empty (not just stale) for as long as the fetch keeps failing.
        let effectiveFetchFrom: Date
        if let watermark {
            if watermark == .distantPast {
                // Still bounded by the cache's own earliest row (read now, before it's deleted),
                // not the literal `.distantPast` sentinel: recomputing from there would pad and
                // recompute every day since roughly year 1, which is an unbounded, unrealistic
                // amount of work (and, via `upsert`, an unbounded write) for what should be "redo
                // however many days were actually cached" — the wipe only needs to guarantee no
                // *stale* row survives, not that the recompute itself reaches back further than
                // the old cache did.
                let earliestBeforeWipe = try? await cache.earliestCachedDay()
                effectiveFetchFrom = earliestBeforeWipe ?? bootstrapSentinel
            } else if let latestCached = try? await cache.latestCachedDay() {
                // (A failed read lands in the `else` below with an empty cache: a full rebuild is
                // the correct answer when the cache's extent is unknown, if not the cheap one.)
                // Never later than the day after the newest cached row: the seed below is the
                // last cached row before `fetchFromStart`, so starting later (e.g. a background
                // import of a day-N activity while the cache only reaches day N-3) would seed
                // day N from day N-3's CTL/ATL and silently skip days N-2 and N-1 — their loads and
                // their decay. Starting at the first uncached day recomputes the gap too.
                let nextDay = calendar.date(byAdding: .day, value: 1, to: latestCached) ?? todayStart
                effectiveFetchFrom = min(watermark, nextDay, todayStart)
            } else {
                // An empty cache has nothing to seed from, so the dirty day alone would start the
                // series cold; rebuild from the beginning instead.
                effectiveFetchFrom = bootstrapSentinel
            }
        } else if let latestCached = try? await cache.latestCachedDay() {
            let nextDay = calendar.date(byAdding: .day, value: 1, to: latestCached) ?? todayStart
            effectiveFetchFrom = min(nextDay, todayStart)
        } else {
            effectiveFetchFrom = bootstrapSentinel
        }

        let upperBound = max(todayStart, publishRange.upperBound)
        // Clamped to `upperBound`, not just day-aligned: `effectiveFetchFrom` can come straight
        // from a dirty watermark (e.g. a newly added `HeartRateZoneSettings.effectiveDate`, which
        // a caller can legitimately set in the future), and an unclamped `fetchFromStart` beyond
        // `upperBound` would build an invalid (`lowerBound > upperBound`) `ClosedRange` below and
        // trap.
        let fetchFromStart = min(calendar.startOfDay(for: effectiveFetchFrom), upperBound)
        // Tracked separately from `?? []` so a failed fetch can't get baked into the cache as if
        // it were a genuine all-rest-day stretch — see the `toCache` guard below. Only the
        // activity fetch gates that guard: `DailyLoadSeries` never reads `plans` for a
        // `day < todayStart` (the only days ever written to the cache), so a `plans`-only failure
        // can't taint what's about to be cached — it only degrades today's/future's *published*
        // estimate, handled separately below.
        let fetchedActivities = try? await stores.activityStore.activities(in: fetchFromStart...upperBound)
        let fetchedPlans = try? await stores.activePlannedActivities(in: fetchFromStart...upperBound)
        let cacheWriteBlocked = fetchedActivities == nil
        let rawActivities = fetchedActivities ?? []
        let rawPlans = fetchedPlans ?? []
        // Like the plans, races only matter from `today` on, so a failed fetch can't taint the cache.
        let fetchedRaces = (try? await stores.raceStore.races(in: fetchFromStart...upperBound)) ?? []

        var days = DailyLoadSeries().days(
            activities: rawActivities,
            plans: rawPlans,
            workouts: workouts,
            races: fetchedRaces,
            estimator: estimator,
            calculators: calculators,
            athlete: athlete,
            today: today,
            courseEstimates: await courseEstimates(rawPlans, fetchedRaces)
        )

        // `DailyLoadSeries` starts its emitted range at the first day with real activity/plan
        // data, which can be later than `fetchFromStart` if there's a genuine no-activity gap
        // right after the boundary — pad the front so the series still starts exactly where the
        // cache needs it to, with zero load for those in-between days.
        if let firstDay = days.first?.day, firstDay > fetchFromStart {
            var padding: [DayLoad] = []
            var day = fetchFromStart
            while day < firstDay {
                padding.append(DayLoad(day: day, load: 0, isProjected: false))
                day = calendar.date(byAdding: .day, value: 1, to: day) ?? firstDay
            }
            days = padding + days
        } else if days.isEmpty {
            days = [DayLoad(day: fetchFromStart, load: 0, isProjected: false)]
        }

        // Same reasoning as the front-padding above, but at the tail: `DailyLoadSeries` also stops
        // at the latest activity/plan (or `today`, whichever is later), which can be short of
        // `upperBound` if `publishRange` extends further into the future than the last planned
        // activity — without this, those trailing days would be missing from `freshPortion` below
        // entirely, rather than present with zero load.
        days = paddedForward(days, through: upperBound, calendar: calendar)

        let seed: (ctl: Double, atl: Double)?
        let recentLoads: [Double]
        if effectiveFetchFrom == bootstrapSentinel {
            seed = nil
            recentLoads = []
        } else {
            // Seeded from `fetchFromStart` (day-aligned), not the raw `effectiveFetchFrom` — a
            // dirty watermark from `markDirty(from:)` is often a mid-day activity timestamp, and
            // `cachedMetrics(immediatelyBefore:)`/`recentLoads(before:)` against that raw timestamp
            // would find *that same day's own* already-cached (about-to-be-recomputed, stale) row
            // as "immediately before" itself, self-seeding day 1 of this recompute from its own
            // pre-edit value instead of the day before it.
            let priorMetrics = try? await cache.cachedMetrics(immediatelyBefore: fetchFromStart)
            seed = priorMetrics.map { ($0.ctl, $0.atl) }
            recentLoads = (try? await cache.recentLoads(before: fetchFromStart, count: parameters.monotonyWindowDays)) ?? []
        }

        let result = FitnessMetricsCalculator().metrics(
            for: days, parameters: parameters, seed: seed, recentLoads: recentLoads
        )

        // Every cache mutation below is skipped when `activities(in:)` failed:
        // `rawActivities`/`rawPlans` are then an empty stand-in for "unknown," not "no
        // activities," and `result`'s `day < todayStart` portion was computed from that stand-in —
        // persisting it would permanently overwrite this range's real history with a bogus
        // all-rest-day series, since `effectiveFetchFrom` only ever advances forward from the
        // latest *cached* day. Leaving the watermark and any pending `.distantPast` wipe untouched
        // here means the next `recompute(asOf:)` retries this exact range (with the old cache rows
        // — stale, but not empty — still in place) instead of silently keeping wrong data or
        // discarding good data it can't yet replace. A `plans(in:)`-only failure doesn't block any
        // of this: `DailyLoadSeries` never reads `plans` for a `day < todayStart`, so it can't have
        // tainted what's about to be cached — it only degrades today's/future's *published*
        // estimate, which is recomputed fresh (never cached) on every call regardless.
        let toCache = result.filter { $0.day < todayStart }
        if cacheWriteBlocked {
            Logging.series.warning(
                "Skipping fitness-metrics cache write for \(fetchFromStart, privacy: .public)...\(upperBound, privacy: .public): activity fetch failed, will retry on next recompute"
            )
        } else {
            if watermark == .distantPast {
                try? await cache.deleteCachedMetrics(from: .distantPast)
            }
            if !toCache.isEmpty {
                try? await cache.upsert(toCache)
            }
            // Skipped if an import (or any other invalidation) landed while this ran: it may be for
            // an activity this recompute's fetch never saw, so the next recompute must still see it.
            if await mayClearWatermark() {
                try? await cache.clearDirtyWatermark()
            }
        }
        if fetchedPlans == nil {
            Logging.series.warning(
                "Fitness-metrics recompute for \(fetchFromStart, privacy: .public)...\(upperBound, privacy: .public) proceeded with an empty plan set: plan fetch failed, today's/future's published estimate may be understated until the next recompute"
            )
        }

        var cachedPortion: [FitnessMetrics] = []
        if let cachedUpperExclusive = calendar.date(byAdding: .day, value: -1, to: fetchFromStart),
            publishRange.lowerBound <= cachedUpperExclusive {
            let cachedRange = publishRange.lowerBound...min(cachedUpperExclusive, publishRange.upperBound)
            cachedPortion = (try? await cache.cachedMetrics(in: cachedRange)) ?? []
        }
        let freshPortion = result.filter { publishRange.contains($0.day) }

        return (cachedPortion + freshPortion).sorted { $0.day < $1.day }
    }
}
