import Foundation

/// An in-memory implementation of all the Core store protocols, for tests and previews.
///
/// A single actor conforming to all the protocols at once is why the per-store mutation methods
/// above are named distinctly (`deletePlan`/`deleteWorkout`/`deleteCycle` rather than a shared
/// `delete(id:)`) — Swift can't satisfy identically-shaped requirements from different protocols
/// with different implementations on one conforming type.
public actor InMemoryStore: ActivityStore, PlanStore, WorkoutLibraryStore, WorkoutTemplateStore, ShoeStore, CycleStore,
    AthleteStore, FitnessMetricsCacheStore, RaceStore, GoalStore, TrainingPlanStore, RouteStore, CourseStore {
    private var activitiesByID: [UUID: Activity] = [:]
    private var dismissed: Set<DismissedOverlap> = []
    private var deletedSources: Set<ActivitySource> = []
    /// Joined activity id → its component ids. See ``ActivityStore/saveJoin(_:components:replacing:)``.
    var componentIDsByJoinID: [UUID: [UUID]] = [:]
    private var plansByID: [UUID: PlannedActivity] = [:]
    private var workoutsByID: [UUID: StructuredWorkout] = [:]
    private var templatesByID: [UUID: WorkoutTemplate] = [:]
    private var shoesByID: [UUID: Shoe] = [:]
    private var cyclesByID: [UUID: TrainingCycle] = [:]
    private var racesByID: [UUID: Race] = [:]
    private var goalsByID: [UUID: Goal] = [:]
    private var trainingPlansByID: [UUID: TrainingPlan] = [:]
    private var profile: AthleteProfile?
    private var anchor: ImportAnchor?
    private var cachedMetricsByDay: [Date: FitnessMetrics] = [:]
    private var cacheDirtyWatermark: Date?
    private var routesByActivityID: [UUID: ActivityRoute] = [:]
    private var activityIDsWithoutRoute: Set<UUID> = []
    private var coursesByID: [UUID: Course] = [:]
    private var courseDeletionsByID: [UUID: Date] = [:]
    private var courseIDsByTemplateID: [UUID: UUID] = [:]
    private var segmentIDsByTemplateID: [UUID: UUID] = [:]

    /// Creates an empty in-memory store.
    public init() {}

    // MARK: ActivityStore

    /// See ``ActivityStore/activities(in:)``.
    public func activities(in range: ClosedRange<Date>) async throws -> [Activity] {
        let hidden = Set(componentIDsByJoinID.values.joined())
        var result = activitiesByID.values.filter { range.contains($0.start) && !hidden.contains($0.id) }
        let shown = Set(result.map(\.id))
        for (joinID, componentIDs) in componentIDsByJoinID where !shown.contains(joinID) {
            let anyComponentInRange = componentIDs.contains { id in activitiesByID[id].map { range.contains($0.start) } ?? false }
            if anyComponentInRange, let joined = activitiesByID[joinID] { result.append(joined) }
        }
        return result
    }

    /// See ``ActivityStore/saveJoin(_:components:replacing:)``.
    public func saveJoin(_ merged: Activity, components: [UUID], replacing replacedJoinIDs: [UUID]) async throws {
        let ignored = Set(replacedJoinIDs).union([merged.id])
        let taken = Set(componentIDsByJoinID.filter { !ignored.contains($0.key) }.values.joined())
        if let duplicate = components.first(where: taken.contains) {
            throw ActivityJoinError.componentAlreadyJoined(duplicate)
        }
        for id in replacedJoinIDs {
            componentIDsByJoinID.removeValue(forKey: id)
            activitiesByID.removeValue(forKey: id)
        }
        activitiesByID[merged.id] = merged.withBestEfforts
        componentIDsByJoinID[merged.id] = components
    }

    /// See ``ActivityStore/backfillBestEfforts()``.
    public func backfillBestEfforts() async throws -> Int {
        let missing = activitiesByID.values.filter { ($0.sport == .running && $0.bestEfforts == nil) || $0.lacksPowerEfforts }
        for activity in missing {
            activitiesByID[activity.id] = activity.withBestEfforts
        }
        return missing.count
    }

    /// See ``ActivityStore/workoutsWithoutWeather()``.
    public func workoutsWithoutWeather() async throws -> [UUID: UUID] {
        var result: [UUID: UUID] = [:]
        for activity in activitiesByID.values where activity.weather == nil {
            if case .healthKit(let workoutID) = activity.source { result[workoutID] = activity.id }
        }
        return result
    }

    /// See ``ActivityStore/setWeather(_:)``.
    public func setWeather(_ weather: [UUID: Weather]) async throws -> Int {
        var count = 0
        for (id, value) in weather where activitiesByID[id] != nil {
            activitiesByID[id]?.weather = value
            count += 1
        }
        return count
    }

    /// See ``ActivityStore/workoutsWithoutHeartRateSensors()``.
    public func workoutsWithoutHeartRateSensors() async throws -> [UUID: UUID] {
        var result: [UUID: UUID] = [:]
        for activity in activitiesByID.values where activity.heartRateSensors == nil && !activity.heartRate.isEmpty {
            if case .healthKit(let workoutID) = activity.source { result[workoutID] = activity.id }
        }
        return result
    }

    /// See ``ActivityStore/setHeartRateSensors(_:)``.
    public func setHeartRateSensors(_ sensors: [UUID: [HeartRateSensor]]) async throws -> Int {
        var count = 0
        for (id, value) in sensors where activitiesByID[id] != nil {
            activitiesByID[id]?.heartRateSensors = value
            count += 1
        }
        return count
    }

    /// See ``ActivityStore/activitiesMissingSeries()``.
    public func activitiesMissingSeries() async throws -> [MissingSeries] {
        activitiesByID.values
            .filter {
                $0.elevationSamples == nil || $0.cadenceSamples == nil || $0.runningDynamics == nil || $0.lacksPower
            }
            .map {
                MissingSeries(
                    activityID: $0.id, source: $0.source, start: $0.start,
                    lacksElevation: $0.elevationSamples == nil, lacksCadence: $0.cadenceSamples == nil,
                    lacksRunningDynamics: $0.runningDynamics == nil, lacksPower: $0.lacksPower
                )
            }
    }

    /// See ``ActivityStore/setSeries(_:)``.
    public func setSeries(_ updates: [UUID: SeriesUpdate]) async throws -> Int {
        var count = 0
        for (id, update) in updates where activitiesByID[id] != nil {
            activitiesByID[id]?.apply(update)
            count += 1
        }
        return count
    }

    /// See ``ActivityStore/dismissedOverlaps()``.
    public func dismissedOverlaps() async throws -> Set<DismissedOverlap> { dismissed }

    /// See ``ActivityStore/dismissOverlap(_:)``.
    public func dismissOverlap(_ overlap: DismissedOverlap) async throws { dismissed.insert(overlap) }

    /// See ``ActivityStore/joinedActivity(containing:)``.
    public func joinedActivity(containing componentID: UUID) async throws -> Activity? {
        componentIDsByJoinID.first { $0.value.contains(componentID) }.flatMap { activitiesByID[$0.key] }
    }

    /// See ``ActivityStore/components(ofJoinedActivity:)``.
    public func components(ofJoinedActivity id: UUID) async throws -> [Activity] {
        (componentIDsByJoinID[id] ?? []).compactMap { activitiesByID[$0] }.sorted { $0.start < $1.start }
    }

    /// See ``ActivityStore/joinedActivityComponentIDs()``.
    public func joinedActivityComponentIDs() async throws -> [UUID: [UUID]] { componentIDsByJoinID }

    /// See ``ActivityStore/unjoinActivity(id:)``.
    public func unjoinActivity(id: UUID) async throws {
        guard componentIDsByJoinID.removeValue(forKey: id) != nil else { return }
        activitiesByID.removeValue(forKey: id)
    }

    /// See ``ActivityStore/upsert(_:)``. Builds a `source` → `id` index once up front (kept in
    /// sync as each activity is applied, so two incoming activities that share a `source` within
    /// the same batch also dedupe against each other, not just against what was already stored)
    /// rather than a linear scan per activity.
    public func upsert(_ activities: [Activity]) async throws {
        var idBySource: [ActivitySource: UUID] = [:]
        for (id, existing) in activitiesByID where existing.source.hasNaturalKey {
            idBySource[existing.source] = id
        }

        for activity in activities {
            if activity.source.hasNaturalKey, let staleID = idBySource[activity.source], staleID != activity.id {
                activitiesByID.removeValue(forKey: staleID)
            }
            activitiesByID[activity.id] = activity.withBestEfforts
            if activity.source.hasNaturalKey {
                idBySource[activity.source] = activity.id
                deletedSources.remove(activity.source)
            }
        }
    }

    /// See ``ActivityStore/activity(source:)``.
    public func activity(source: ActivitySource) async throws -> Activity? {
        activitiesByID.values.first { $0.source == source }
    }

    /// See ``ActivityStore/activity(id:)``.
    public func activity(id: UUID) async throws -> Activity? {
        activitiesByID[id]
    }

    /// See ``ActivityStore/activitySources()``.
    public func activitySources() async throws -> [ActivitySourceEntry] {
        activitiesByID.values.map(ActivitySourceEntry.init).sorted { $0.start > $1.start }
    }

    /// See ``ActivityStore/deleteActivity(source:)``. Deletes the activity's route too (see
    /// ``RouteStore``).
    public func deleteActivity(source: ActivitySource) async throws {
        guard let id = activitiesByID.values.first(where: { $0.source == source })?.id else { return }
        activitiesByID.removeValue(forKey: id)
        forgetRoute(activityID: id)
        // A piece removed at its origin leaves its joined activity describing a session that no
        // longer exists as recorded, so the join dissolves and the surviving pieces reappear.
        for (joinID, componentIDs) in componentIDsByJoinID where componentIDs.contains(id) {
            componentIDsByJoinID.removeValue(forKey: joinID)
            activitiesByID.removeValue(forKey: joinID)
        }
    }

    /// See ``ActivityStore/deleteActivity(id:)``. Deletes the activity's route too (and those of
    /// the join pieces deleted with it; see ``RouteStore``).
    public func deleteActivity(id: UUID) async throws {
        if let componentIDs = componentIDsByJoinID.removeValue(forKey: id) {
            let stillJoined = Set(componentIDsByJoinID.values.joined())
            for componentID in componentIDs where !stillJoined.contains(componentID) {
                try await deleteActivity(id: componentID)
            }
        }
        if let activity = activitiesByID[id], activity.source.hasNaturalKey {
            deletedSources.insert(activity.source)
        }
        activitiesByID.removeValue(forKey: id)
        forgetRoute(activityID: id)
    }

    /// Removes the route of a deleted activity and its "checked without a route" mark.
    private func forgetRoute(activityID: UUID) {
        routesByActivityID.removeValue(forKey: activityID)
        activityIDsWithoutRoute.remove(activityID)
    }

    /// See ``ActivityStore/tombstonedSources(among:)``.
    public func tombstonedSources(among sources: [ActivitySource]) async throws -> Set<ActivitySource> {
        Set(sources).intersection(deletedSources)
    }

    /// See ``ActivityStore/deduplicateActivities()``. See ``ActivityDeduplication/ordered(_:)``
    /// for which duplicate is kept.
    @discardableResult
    public func deduplicateActivities() async throws -> [Activity] {
        var bySource: [ActivitySource: [Activity]] = [:]
        for activity in activitiesByID.values where activity.source.hasNaturalKey {
            bySource[activity.source, default: []].append(activity)
        }

        var removed: [Activity] = []
        for group in bySource.values where group.count > 1 {
            let sorted = ActivityDeduplication.ordered(group)
            for duplicate in sorted.dropFirst() {
                activitiesByID.removeValue(forKey: duplicate.id)
                forgetRoute(activityID: duplicate.id)
                removed.append(duplicate)
            }
        }
        return removed.sorted { $0.start < $1.start }
    }

    // MARK: PlanStore

    /// See ``PlanStore/plans(in:)``.
    public func plans(in range: ClosedRange<Date>) async throws -> [PlannedActivity] {
        plansByID.values.filter { range.contains($0.date) }
    }

    /// See ``PlanStore/upsert(_:)``.
    public func upsert(_ plans: [PlannedActivity]) async throws {
        for plan in plans {
            plansByID[plan.id] = plan
        }
    }

    /// See ``PlanStore/plan(id:)``.
    public func plan(id: UUID) async throws -> PlannedActivity? {
        plansByID[id]
    }

    /// See ``PlanStore/deletePlan(id:)``.
    public func deletePlan(id: UUID) async throws {
        plansByID.removeValue(forKey: id)
    }

    // MARK: WorkoutLibraryStore

    /// See ``WorkoutLibraryStore/workouts()``.
    public func workouts() async throws -> [StructuredWorkout] {
        Array(workoutsByID.values)
    }

    /// See ``WorkoutLibraryStore/workout(id:)``.
    public func workout(id: UUID) async throws -> StructuredWorkout? {
        workoutsByID[id]
    }

    /// See ``WorkoutLibraryStore/upsert(_:)``.
    public func upsert(_ workouts: [StructuredWorkout]) async throws {
        for workout in workouts {
            workoutsByID[workout.id] = workout
        }
    }

    /// See ``WorkoutLibraryStore/deleteWorkout(id:)``.
    public func deleteWorkout(id: UUID) async throws {
        workoutsByID.removeValue(forKey: id)
    }

    // MARK: WorkoutTemplateStore

    /// See ``WorkoutTemplateStore/templates()``.
    public func templates() async throws -> [WorkoutTemplate] {
        Array(templatesByID.values)
    }

    /// See ``WorkoutTemplateStore/template(id:)``.
    public func template(id: UUID) async throws -> WorkoutTemplate? {
        templatesByID[id]
    }

    /// See ``WorkoutTemplateStore/upsert(_:)``.
    public func upsert(_ templates: [WorkoutTemplate]) async throws {
        for template in templates {
            templatesByID[template.id] = template
        }
    }

    /// See ``WorkoutTemplateStore/deleteTemplate(id:)``.
    public func deleteTemplate(id: UUID) async throws {
        templatesByID.removeValue(forKey: id)
    }

    // MARK: ShoeStore

    /// See ``ShoeStore/shoes()``.
    public func shoes() async throws -> [Shoe] {
        Array(shoesByID.values)
    }

    /// See ``ShoeStore/upsert(_:)``.
    public func upsert(_ shoes: [Shoe]) async throws {
        for shoe in shoes {
            shoesByID[shoe.id] = shoe
        }
    }

    /// See ``ShoeStore/deleteShoe(id:)``.
    public func deleteShoe(id: UUID) async throws {
        shoesByID.removeValue(forKey: id)
    }

    // MARK: CycleStore

    /// See ``CycleStore/cycles(in:)``.
    public func cycles(in range: ClosedRange<Date>) async throws -> [TrainingCycle] {
        cyclesByID.values.filter { $0.dateRange.overlaps(range) }
    }

    /// See ``CycleStore/cycle(id:)``.
    public func cycle(id: UUID) async throws -> TrainingCycle? {
        cyclesByID[id]
    }

    /// See ``CycleStore/upsert(_:)``. Nesting/overlap validation is shared with every other
    /// `CycleStore` conformer via ``CycleNestingValidator``.
    public func upsert(_ cycles: [TrainingCycle]) async throws {
        try CycleNestingValidator.validate(cycles, existing: cyclesByID)
        for cycle in cycles {
            cyclesByID[cycle.id] = cycle
        }
    }

    /// See ``CycleStore/deleteCycle(id:)``.
    public func deleteCycle(id: UUID) async throws {
        guard !cyclesByID.values.contains(where: { $0.parentID == id }) else {
            throw CycleStoreError.hasChildren(id)
        }
        cyclesByID.removeValue(forKey: id)
    }

    // MARK: GoalStore

    /// See ``GoalStore/goals()``.
    public func goals() async throws -> [Goal] {
        Array(goalsByID.values)
    }

    /// See ``GoalStore/goal(id:)``.
    public func goal(id: UUID) async throws -> Goal? {
        goalsByID[id]
    }

    /// See ``GoalStore/upsert(_:)``.
    public func upsert(_ goals: [Goal]) async throws {
        for goal in goals {
            goalsByID[goal.id] = goal
        }
    }

    /// See ``GoalStore/deleteGoal(id:)``.
    public func deleteGoal(id: UUID) async throws {
        goalsByID.removeValue(forKey: id)
    }

    // MARK: RaceStore

    /// See ``RaceStore/races(in:)``.
    public func races(in range: ClosedRange<Date>) async throws -> [Race] {
        racesByID.values.filter { range.contains($0.date) }
    }

    /// See ``RaceStore/race(id:)``.
    public func race(id: UUID) async throws -> Race? {
        racesByID[id]
    }

    /// See ``RaceStore/upsert(_:)``.
    public func upsert(_ races: [Race]) async throws {
        try races.forEach { try $0.validate() }
        for race in races {
            racesByID[race.id] = race
        }
    }

    /// See ``RaceStore/deleteRace(id:)``.
    public func deleteRace(id: UUID) async throws {
        racesByID.removeValue(forKey: id)
    }

    // MARK: AthleteStore

    /// See ``AthleteStore/athleteProfile()``.
    public func athleteProfile() async throws -> AthleteProfile? {
        profile
    }

    /// See ``AthleteStore/save(_:)``.
    public func save(_ profile: AthleteProfile) async throws {
        self.profile = profile
    }

    /// See ``AthleteStore/importAnchor()``.
    public func importAnchor() async throws -> ImportAnchor? {
        anchor
    }

    /// See ``AthleteStore/saveImportAnchor(_:)``.
    public func saveImportAnchor(_ anchor: ImportAnchor?) async throws {
        self.anchor = anchor
    }

    // MARK: FitnessMetricsCacheStore

    /// See ``FitnessMetricsCacheStore/cachedMetrics(in:)``.
    public func cachedMetrics(in range: ClosedRange<Date>) async throws -> [FitnessMetrics] {
        cachedMetricsByDay.values.filter { range.contains($0.day) }
    }

    /// See ``FitnessMetricsCacheStore/cachedMetrics(immediatelyBefore:)``.
    public func cachedMetrics(immediatelyBefore date: Date) async throws -> FitnessMetrics? {
        cachedMetricsByDay.values.filter { $0.day < date }.max { $0.day < $1.day }
    }

    /// See ``FitnessMetricsCacheStore/recentLoads(before:count:)``.
    public func recentLoads(before date: Date, count: Int) async throws -> [Double] {
        cachedMetricsByDay.values
            .filter { $0.day < date }
            .sorted { $0.day < $1.day }
            .suffix(count)
            .map(\.load)
    }

    /// See ``FitnessMetricsCacheStore/latestCachedDay()``.
    public func latestCachedDay() async throws -> Date? {
        cachedMetricsByDay.keys.max()
    }

    /// See ``FitnessMetricsCacheStore/earliestCachedDay()``.
    public func earliestCachedDay() async throws -> Date? {
        cachedMetricsByDay.keys.min()
    }

    /// See ``FitnessMetricsCacheStore/upsert(_:)``.
    public func upsert(_ metrics: [FitnessMetrics]) async throws {
        for metric in metrics {
            cachedMetricsByDay[metric.day] = metric
        }
    }

    /// See ``FitnessMetricsCacheStore/deleteCachedMetrics(from:)``.
    public func deleteCachedMetrics(from date: Date) async throws {
        cachedMetricsByDay = cachedMetricsByDay.filter { $0.key < date }
    }

    /// See ``FitnessMetricsCacheStore/dirtyWatermark()``.
    public func dirtyWatermark() async throws -> Date? {
        cacheDirtyWatermark
    }

    /// See ``FitnessMetricsCacheStore/markDirty(from:)``.
    public func markDirty(from date: Date) async throws {
        cacheDirtyWatermark = min(cacheDirtyWatermark ?? .distantFuture, date)
    }

    /// See ``FitnessMetricsCacheStore/clearDirtyWatermark()``.
    public func clearDirtyWatermark() async throws {
        cacheDirtyWatermark = nil
    }

    // MARK: TrainingPlanStore

    /// See ``TrainingPlanStore/trainingPlans()``.
    public func trainingPlans() async throws -> [TrainingPlan] {
        Array(trainingPlansByID.values)
    }

    /// See ``TrainingPlanStore/trainingPlan(id:)``.
    public func trainingPlan(id: UUID) async throws -> TrainingPlan? {
        trainingPlansByID[id]
    }

    /// See ``TrainingPlanStore/upsertTrainingPlan(_:cancelingActivePlanOn:)``.
    public func upsertTrainingPlan(_ plan: TrainingPlan, cancelingActivePlanOn date: Date?) async throws {
        if plan.status == .active {
            for other in trainingPlansByID.values where other.status == .active && other.id != plan.id {
                var demoted = other
                demoted.status = date == nil ? .draft : .cancelled
                demoted.cancelledDate = date
                trainingPlansByID[other.id] = demoted
            }
        }
        trainingPlansByID[plan.id] = plan
    }

    /// See ``TrainingPlanStore/adoptUnassigned(intoActivePlanOrNew:)``.
    public func adoptUnassigned(intoActivePlanOrNew newPlan: TrainingPlan) async throws -> Bool {
        let orphanPlans = plansByID.values.filter { $0.planID == nil }
        let orphanCycles = cyclesByID.values.filter { $0.planID == nil }
        guard !orphanPlans.isEmpty || !orphanCycles.isEmpty else { return false }
        let target = trainingPlansByID.values.canonicalActivePlan ?? newPlan
        trainingPlansByID[target.id] = target
        for var plan in orphanPlans {
            plan.planID = target.id
            plansByID[plan.id] = plan
        }
        for var cycle in orphanCycles {
            cycle.planID = target.id
            cyclesByID[cycle.id] = cycle
        }
        return true
    }

    /// See ``TrainingPlanStore/insertTrainingPlan(_:cycles:plannedActivities:)``.
    public func insertTrainingPlan(_ plan: TrainingPlan, cycles: [TrainingCycle], plannedActivities: [PlannedActivity]) async throws {
        try CycleNestingValidator.validate(cycles, existing: cyclesByID)
        try await upsertTrainingPlan(plan)
        for cycle in cycles { cyclesByID[cycle.id] = cycle }
        for planned in plannedActivities { plansByID[planned.id] = planned }
    }

    /// See ``TrainingPlanStore/deleteTrainingPlan(id:)``.
    public func deleteTrainingPlan(id: UUID) async throws {
        guard trainingPlansByID[id] != nil else { return }
        guard !plansByID.values.contains(where: { $0.planID == id && $0.completedActivityID != nil }) else {
            throw TrainingPlanError.hasCompletedWorkouts(id)
        }
        trainingPlansByID.removeValue(forKey: id)
        for cycle in cyclesByID.values where cycle.planID == id {
            cyclesByID.removeValue(forKey: cycle.id)
        }
        for plan in plansByID.values where plan.planID == id {
            plansByID.removeValue(forKey: plan.id)
        }
    }

    // MARK: RouteStore

    /// See ``RouteStore/saveRoute(_:)``.
    public func saveRoute(_ route: ActivityRoute) async throws {
        routesByActivityID[route.activityID] = route
        activityIDsWithoutRoute.remove(route.activityID)
    }

    /// See ``RouteStore/route(activityID:)``.
    public func route(activityID: UUID) async throws -> ActivityRoute? {
        routesByActivityID[activityID]
    }

    /// See ``RouteStore/activityIDsWithRoute()``.
    public func activityIDsWithRoute() async throws -> Set<UUID> {
        Set(routesByActivityID.keys)
    }

    /// See ``RouteStore/deleteRoute(activityID:)``.
    public func deleteRoute(activityID: UUID) async throws {
        routesByActivityID.removeValue(forKey: activityID)
    }

    /// See ``RouteStore/activityIDsCheckedWithoutRoute()``.
    public func activityIDsCheckedWithoutRoute() async throws -> Set<UUID> {
        activityIDsWithoutRoute
    }

    /// See ``RouteStore/markCheckedWithoutRoute(_:)``.
    public func markCheckedWithoutRoute(_ activityIDs: Set<UUID>) async throws {
        activityIDsWithoutRoute.formUnion(activityIDs.filter { routesByActivityID[$0] == nil })
    }

    /// See ``RouteStore/unmarkCheckedWithoutRoute(_:)``.
    public func unmarkCheckedWithoutRoute(_ activityIDs: Set<UUID>) async throws {
        activityIDsWithoutRoute.subtract(activityIDs)
    }

    // MARK: CourseStore

    /// See ``CourseStore/saveCourse(_:)``.
    public func saveCourse(_ course: Course) async throws {
        coursesByID[course.id] = course
        courseDeletionsByID.removeValue(forKey: course.id)
    }

    /// See ``CourseStore/course(id:)``.
    public func course(id: UUID) async throws -> Course? {
        coursesByID[id]
    }

    /// See ``CourseStore/courseSummaries()``.
    public func courseSummaries() async throws -> [CourseSummary] {
        coursesByID.values.map(\.summary)
    }

    /// See ``CourseStore/deleteCourse(id:at:)``.
    public func deleteCourse(id: UUID, at date: Date) async throws {
        coursesByID.removeValue(forKey: id)
        courseDeletionsByID[id] = date
    }

    /// See ``CourseStore/courseDeletions()``.
    public func courseDeletions() async throws -> [CourseDeletion] {
        courseDeletionsByID.map { CourseDeletion(id: $0.key, deletedAt: $0.value) }
    }

    /// See ``CourseStore/templateCourseDefaults()``.
    public func templateCourseDefaults() async throws -> [UUID: UUID] {
        courseIDsByTemplateID
    }

    /// See ``CourseStore/setTemplateCourseDefault(_:forTemplate:at:)``.
    public func setTemplateCourseDefault(_ courseID: UUID?, forTemplate templateID: UUID, at date: Date) async throws {
        courseIDsByTemplateID[templateID] = courseID
    }

    /// See ``CourseStore/templateTestSegments()``.
    public func templateTestSegments() async throws -> [UUID: UUID] {
        segmentIDsByTemplateID
    }

    /// See ``CourseStore/setTemplateTestSegment(_:forTemplate:at:)``.
    public func setTemplateTestSegment(_ segmentID: UUID?, forTemplate templateID: UUID, at date: Date) async throws {
        segmentIDsByTemplateID[templateID] = segmentID
    }
}
