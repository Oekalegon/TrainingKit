/// Bundles the Core store protocols so callers (``TrainingModel`` here, the MVP 2 LLM tool
/// layer later) can pass one value instead of one parameter per store.
public struct StoreSet: Sendable {
    /// Storage for completed activities.
    public var activityStore: any ActivityStore
    /// Storage for planned activities.
    public var planStore: any PlanStore
    /// Storage for the workout library.
    public var workoutStore: any WorkoutLibraryStore
    /// Storage for training cycles.
    public var cycleStore: any CycleStore
    /// Storage for races.
    public var raceStore: any RaceStore
    /// Storage for the athlete profile.
    public var athleteStore: any AthleteStore
    /// Storage for goals. `nil` leaves ``TrainingModel/goals`` empty, and makes adding or removing
    /// a goal throw ``GoalStoreError/notConfigured``.
    public var goalStore: (any GoalStore)?
    /// Storage for the athlete's own workout templates (MVP2-140). `nil` leaves
    /// ``TrainingModel/templates`` empty, and makes adding or removing a template throw
    /// ``WorkoutTemplateStoreError/notConfigured``.
    public var templateStore: (any WorkoutTemplateStore)?
    /// Storage for the athlete's shoes (IOS-145). `nil` leaves ``TrainingModel/shoes`` empty, and makes saving or
    /// removing a pair throw ``ShoeStoreError/notConfigured``.
    public var shoeStore: (any ShoeStore)?
    /// Where ``TrainingPlan`` values live; `nil` means there are no plans and every planned workout and
    /// cycle counts (MVP5-124).
    public var trainingPlanStore: (any TrainingPlanStore)?
    /// Storage for the persisted CTL/ATL/TSB/monotony/strain cache. `nil` disables caching
    /// entirely — ``TrainingModel`` recomputes the full daily series from scratch on every
    /// `recompute(asOf:)`, exactly as it did before this store existed.
    public var fitnessMetricsCacheStore: (any FitnessMetricsCacheStore)?
    /// Storage for the routes of completed activities (MAC-108), kept on the device: what
    /// ``TrainingModel/route(activityID:)`` reads and ``TrainingModel/catchUpRoutes(using:limit:)``
    /// fills, and where an import's routes of workouts it doesn't keep (a deleted source) are
    /// removed from. Give an importer the same store (`HealthKitActivityImporter`'s `routeStore`).
    /// `nil` means routes aren't kept: ``TrainingModel/route(activityID:)`` returns `nil` and
    /// ``TrainingModel/catchUpRoutes(using:limit:)`` does nothing.
    public var routeStore: (any RouteStore)?
    /// Where courses for coming runs are kept (IOS-156); without one the model's course functions throw
    /// ``CourseStoreError/notConfigured`` and ``TrainingModel/courses`` stays empty.
    public var courseStore: (any CourseStore)?

    /// Creates a store set.
    ///
    /// - Parameters:
    ///   - activityStore: Storage for completed activities.
    ///   - planStore: Storage for planned activities.
    ///   - workoutStore: Storage for the workout library.
    ///   - cycleStore: Storage for training cycles.
    ///   - raceStore: Storage for races.
    ///   - athleteStore: Storage for the athlete profile.
    ///   - fitnessMetricsCacheStore: Storage for the persisted fitness-metrics cache; defaults to
    ///     `nil` (caching disabled), so every existing caller is unaffected.
    ///   - goalStore: Storage for goals; defaults to `nil` (no goals), so every existing caller is
    ///     unaffected.
    ///   - templateStore: Storage for custom workout templates; defaults to `nil` (none), so every
    ///     existing caller is unaffected.
    ///   - trainingPlanStore: Storage for training plans; defaults to `nil` (no plans: every planned
    ///     workout and cycle counts), so every existing caller is unaffected.
    ///   - routeStore: Storage for activity routes; defaults to `nil` (routes aren't kept), so every
    ///     existing caller is unaffected.
    ///   - shoeStore: Storage for shoes; defaults to `nil` (none), so every existing caller is unaffected.
    ///   - courseStore: Storage for courses; defaults to `nil` (none), so every existing caller is unaffected.
    public init(
        activityStore: any ActivityStore,
        planStore: any PlanStore,
        workoutStore: any WorkoutLibraryStore,
        cycleStore: any CycleStore,
        raceStore: any RaceStore,
        athleteStore: any AthleteStore,
        fitnessMetricsCacheStore: (any FitnessMetricsCacheStore)? = nil,
        goalStore: (any GoalStore)? = nil,
        templateStore: (any WorkoutTemplateStore)? = nil,
        trainingPlanStore: (any TrainingPlanStore)? = nil,
        routeStore: (any RouteStore)? = nil,
        shoeStore: (any ShoeStore)? = nil,
        courseStore: (any CourseStore)? = nil
    ) {
        self.activityStore = activityStore
        self.planStore = planStore
        self.workoutStore = workoutStore
        self.cycleStore = cycleStore
        self.raceStore = raceStore
        self.athleteStore = athleteStore
        self.fitnessMetricsCacheStore = fitnessMetricsCacheStore
        self.goalStore = goalStore
        self.templateStore = templateStore
        self.trainingPlanStore = trainingPlanStore
        self.routeStore = routeStore
        self.shoeStore = shoeStore
        self.courseStore = courseStore
    }
}
