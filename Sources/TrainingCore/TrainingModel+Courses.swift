import Foundation

/// Courses for coming runs and races (IOS-156).
extension TrainingModel {
    /// The name a course gets when it is saved with an empty one.
    public static let untitledCourseName = "Course"

    /// The course with id `id`, with its points, or `nil` when there is none (or no ``CourseStore``).
    ///
    /// - Parameter id: The course's id.
    public func course(id: UUID) async throws -> Course? {
        try await stores.courseStore?.course(id: id)
    }

    /// Adds `course`, or saves changes to it, and reloads ``courses``. The name is trimmed, and an empty one becomes
    /// ``untitledCourseName``; ``Course/modifiedAt`` becomes `now`.
    ///
    /// - Parameters:
    ///   - course: The course to save.
    ///   - now: When the change is made.
    /// - Returns: The course as saved.
    /// - Throws: ``CourseStoreError/notConfigured`` without a ``CourseStore``, ``CourseStoreError/tooFewPoints``
    ///   when fewer than two points have a valid coordinate, or whatever the store throws.
    @discardableResult
    public func save(_ course: Course, asOf now: Date = .now) async throws -> Course {
        guard let store = stores.courseStore else { throw CourseStoreError.notConfigured }
        guard course.points.lazy.filter(\.hasValidCoordinate).count >= 2 else { throw CourseStoreError.tooFewPoints }
        var course = course
        let name = course.name.trimmingCharacters(in: .whitespacesAndNewlines)
        course.name = name.isEmpty ? Self.untitledCourseName : name
        course.modifiedAt = now
        try await store.saveCourse(course)
        try await reloadCourses()
        await recomputeForCourses(asOf: now)
        return course
    }

    /// Renames the course with id `id`. See ``save(_:asOf:)-(Course,_)`` for how the name is treated.
    ///
    /// - Parameters:
    ///   - id: The course's id.
    ///   - name: The new name.
    ///   - now: When the change is made.
    /// - Throws: ``CourseStoreError/notConfigured`` without a ``CourseStore``, ``CourseStoreError/notFound`` when
    ///   there is no such course, or whatever the store throws.
    public func renameCourse(id: UUID, to name: String, asOf now: Date = .now) async throws {
        guard let store = stores.courseStore else { throw CourseStoreError.notConfigured }
        guard var course = try await store.course(id: id) else { throw CourseStoreError.notFound }
        course.name = name
        try await save(course, asOf: now)
    }

    /// Deletes the course with id `id`, takes it off every planned workout, race and template default that had it (at any
    /// date, not only the loaded range), and reloads ``courses``, ``plans``, ``races`` and ``templateCourseDefaults``. The deletion is remembered
    /// (``CourseStore/courseDeletions()``). An id that doesn't exist is remembered as deleted all the same.
    ///
    /// The workouts and races are cleared first and the course deleted last, so a failure part-way leaves the course
    /// in place to delete again rather than links to a course that is gone.
    ///
    /// - Parameters:
    ///   - id: The course's id.
    ///   - now: When it is deleted.
    /// - Throws: ``CourseStoreError/notConfigured`` without a ``CourseStore``, or whatever the stores throw.
    public func deleteCourse(id: UUID, asOf now: Date = .now) async throws {
        guard let store = stores.courseStore else { throw CourseStoreError.notConfigured }
        let everything = Date.distantPast...Date.distantFuture
        let plansWithIt = try await stores.planStore.plans(in: everything)
            .filter { $0.courseID == id || $0.testSegmentID == id }
        if !plansWithIt.isEmpty {
            try await stores.planStore.upsert(plansWithIt.map { plan in
                var plan = plan
                if plan.courseID == id { plan.courseID = nil }
                if plan.testSegmentID == id { plan.testSegmentID = nil }
                return plan
            })
        }
        let racesWithIt = try await stores.raceStore.races(in: everything).filter { $0.courseID == id }
        if !racesWithIt.isEmpty {
            try await stores.raceStore.upsert(racesWithIt.map { race in
                var race = race
                race.courseID = nil
                return race
            })
        }
        for (templateID, courseID) in try await store.templateCourseDefaults() where courseID == id {
            try await store.setTemplateCourseDefault(nil, forTemplate: templateID, at: now)
        }
        for (templateID, segmentID) in try await store.templateTestSegments() where segmentID == id {
            try await store.setTemplateTestSegment(nil, forTemplate: templateID, at: now)
        }
        try await store.deleteCourse(id: id, at: now)
        try await reloadCourses()
        templateCourseDefaults = try await store.templateCourseDefaults()
        templateTestSegments = try await store.templateTestSegments()
        try await reloadPlansAndRacesForCourses(asOf: now)
    }

    /// Sets the course of the planned workout with id `planID`, or takes it off with `nil`, and reloads ``plans``.
    /// Changes nothing else about the plan; ``metrics`` is recomputed, as the load of the day goes by the course. A plan
    /// id that doesn't exist is a no-op.
    ///
    /// - Parameters:
    ///   - courseID: The course; `nil` for not set, so the template's default or the race's course applies; or
    ///     ``PlannedActivity/noCourseID`` for no course whatever those are.
    ///   - planID: The planned workout.
    /// - Throws: ``CourseStoreError/notFound`` when `courseID` names no stored course (only checked when there is a
    ///   ``CourseStore``), ``CourseStoreError/testSegmentNotOnCourse`` when the plan has a test segment of its own that
    ///   the course doesn't contain (a segment followed from the template doesn't stop it), or whatever the stores throw.
    public func setCourse(_ courseID: UUID?, forPlan planID: UUID) async throws {
        if courseID != PlannedActivity.noCourseID { try await checkCourseExists(courseID) }
        guard var plan = try await stores.planStore.plan(id: planID), plan.courseID != courseID else { return }
        try await checkTestSegment(plan.testSegmentID, isOnCourse: courseID)
        plan.courseID = courseID
        try await stores.planStore.upsert([plan])
        try await reloadPlansAndRacesForCourses()
    }

    /// Sets the course of the race with id `raceID`, or takes it off with `nil`, and reloads ``races``. A race id that
    /// doesn't exist is a no-op.
    ///
    /// - Parameters:
    ///   - courseID: The course, or `nil` for none.
    ///   - raceID: The race.
    /// - Throws: ``CourseStoreError/notFound`` when `courseID` names no stored course (only checked when there is a
    ///   ``CourseStore``), or whatever the stores throw.
    public func setCourse(_ courseID: UUID?, forRace raceID: UUID) async throws {
        try await checkCourseExists(courseID)
        guard var race = try await stores.raceStore.race(id: raceID), race.courseID != courseID else { return }
        race.courseID = courseID
        try await stores.raceStore.upsert([race])
        try await reloadPlansAndRacesForCourses()
    }

    /// Sets the default course of a template (TRN-55), or takes it off with `nil`, and reloads
    /// ``templateCourseDefaults``. Planned workouts made from the template and without a course of their own follow it.
    ///
    /// Done ones keep where they were run: when the default changes or is taken off, those (at any date) that followed
    /// the old one get it as their own course, so that results aren't compared as if run on the new one. Setting a first
    /// default writes nothing: done workouts without a course then count as run on it.
    ///
    /// - Parameters:
    ///   - courseID: The course, or `nil` for none.
    ///   - templateID: The template, built-in or the athlete's own.
    ///   - now: When it is set.
    /// - Throws: ``CourseStoreError/notConfigured`` without a ``CourseStore``, ``CourseStoreError/notFound`` when
    ///   `courseID` names no stored course, ``CourseStoreError/testSegmentNotOnCourse`` when it doesn't contain the
    ///   template's default test segment, or whatever the store throws.
    public func setDefaultCourse(_ courseID: UUID?, forTemplate templateID: UUID, asOf now: Date = .now) async throws {
        guard let store = stores.courseStore else { throw CourseStoreError.notConfigured }
        try await checkCourseExists(courseID)
        try await checkTestSegment(store.templateTestSegments()[templateID], isOnCourse: courseID)
        let previous = try await store.templateCourseDefaults()[templateID]
        // Before the default changes, so that a failure part-way leaves it in place to set again.
        if let previous, previous != courseID {
            try await keepOnDonePlans(previous, \.courseID, ofTemplate: templateID)
        }
        try await store.setTemplateCourseDefault(courseID, forTemplate: templateID, at: now)
        templateCourseDefaults = try await store.templateCourseDefaults()
        await recomputeForCourses(asOf: now)
    }

    /// Gives `id` to every done plan of the template's workouts that has nothing of its own in `field`.
    func keepOnDonePlans(
        _ id: UUID, _ field: WritableKeyPath<PlannedActivity, UUID?>, ofTemplate templateID: UUID
    ) async throws {
        let workoutIDs = Set(try await stores.workoutStore.workouts().filter { $0.templateID == templateID }.map(\.id))
        let done = try await stores.planStore.plans(in: Date.distantPast...Date.distantFuture).filter {
            $0.completedActivityID != nil && $0[keyPath: field] == nil && workoutIDs.contains($0.workoutID)
        }
        guard !done.isEmpty else { return }
        try await stores.planStore.upsert(done.map { plan in
            var plan = plan
            plan[keyPath: field] = id
            return plan
        })
        // Done plans count their activity, so the series is left as it is; the caller recomputes for its own change.
        try await reloadPlansAndRaces()
    }

    /// The default course of the template `plan`'s workout was made from (TRN-55), if it has one, whatever course the
    /// plan itself has. Looks at the loaded ``workouts``.
    ///
    /// - Parameter plan: The planned workout.
    public func templateCourseID(for plan: PlannedActivity) -> UUID? {
        guard let templateID = workouts.first(where: { $0.id == plan.workoutID })?.templateID else { return nil }
        return templateCourseDefaults[templateID]
    }

    /// The course a planned workout is run on: its own, or else its template's default (TRN-55), or else that of a race
    /// on the same calendar day (the race-day workout shows the race's course; with several races that day, the most
    /// important one with a course). `nil` when none has one, or the plan's own is ``PlannedActivity/noCourseID``. Looks
    /// at the loaded ``workouts`` and ``races`` only, and doesn't check that the course is on this device.
    ///
    /// - Parameters:
    ///   - plan: The planned workout.
    ///   - calendar: The calendar that decides what a day is.
    public func courseID(for plan: PlannedActivity, calendar: Calendar = .current) -> UUID? {
        courseID(for: plan, races: races, calendar: calendar)
    }

    /// ``courseID(for:calendar:)`` with the races of `races` instead of the loaded ones.
    func courseID(for plan: PlannedActivity, races: [Race], calendar: Calendar) -> UUID? {
        if let own = plan.courseID { return own == PlannedActivity.noCourseID ? nil : own }
        if let fromTemplate = templateCourseID(for: plan) { return fromTemplate }
        return races
            .filter { calendar.isDate($0.date, inSameDayAs: plan.date) }
            .filter { $0.courseID != nil }
            .min { Self.importance(of: $0.priority) < Self.importance(of: $1.priority) }?
            .courseID
    }

    /// The rank of `priority` in ``RacePriority/allCases``, 0 for the most important.
    private static func importance(of priority: RacePriority) -> Int {
        RacePriority.allCases.firstIndex(of: priority) ?? RacePriority.allCases.count
    }

    /// Reloads ``courses`` from the store.
    func reloadCourses() async throws {
        courses = try await sortedCourses()
    }

    /// The stored courses by name; none without a ``CourseStore``.
    func sortedCourses() async throws -> [CourseSummary] {
        (try await stores.courseStore?.courseSummaries() ?? [])
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Throws ``CourseStoreError/notFound`` when there is a ``CourseStore`` and `courseID` is an id it doesn't have.
    func checkCourseExists(_ courseID: UUID?) async throws {
        guard let courseID, let store = stores.courseStore else { return }
        guard try await store.course(id: courseID) != nil else { throw CourseStoreError.notFound }
    }

    /// Reloads ``plans`` and ``races`` in the loaded range, when one is loaded, and recomputes ``metrics``, whose
    /// planned days go by the courses (APP-35).
    func reloadPlansAndRacesForCourses(asOf today: Date = .now) async throws {
        try await reloadPlansAndRaces()
        await recomputeForCourses(asOf: today)
    }

    /// Reloads ``plans`` and ``races`` in the loaded range, when one is loaded.
    private func reloadPlansAndRaces() async throws {
        guard let range = loadedRange else { return }
        plans = try await stores.activePlannedActivities(in: range)
        races = try await stores.raceStore.races(in: range)
    }

    /// Recomputes ``metrics`` after a change to a course or to where one is used; only when a range is loaded. A course
    /// is no part of the load estimator, so the kept one stays.
    func recomputeForCourses(asOf today: Date) async {
        guard loadedRange != nil else { return }
        await recompute(asOf: today, refinedEstimatorIsCurrent: true)
    }

    /// What the planned workouts among `plans` that are still to be run on a course come to there, by plan id, for the
    /// planned days of ``metrics`` (see ``DailyLoadSeries``). Days before `today` count what was done, done plans
    /// their activity, and a plan with a load of its own that load, so none of those are worked out.
    ///
    /// - Parameters:
    ///   - plans: The planned workouts of the series.
    ///   - races: The races of the series, whose courses apply on their day.
    ///   - today: The day the series takes as today.
    func courseEstimates(
        for plans: [PlannedActivity], races: [Race], asOf today: Date
    ) async -> [UUID: CourseEstimate] {
        guard let store = stores.courseStore else { return [:] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = athlete.timeZone
        let todayStart = calendar.startOfDay(for: today)
        let workoutsByID = Dictionary(workouts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var courses: [UUID: Course?] = [:]
        var runs: [(plan: PlannedActivity, workout: StructuredWorkout, course: Course, isMinimum: Bool)] = []
        for plan in plans
        where plan.date >= todayStart && plan.completedActivityID == nil && plan.expectedLoadOverride == nil {
            guard let workout = workoutsByID[plan.workoutID],
                  let courseID = courseID(for: plan, races: races, calendar: calendar) else { continue }
            if courses[courseID] == nil { courses[courseID] = .some(try? await store.course(id: courseID)) }
            guard let course = courses[courseID] ?? nil else { continue }
            // A test is run over its segment of the course and around it, so the course is the least of it.
            runs.append((plan, workout, course, workout.purpose != .general && testSegmentID(for: plan) != nil))
        }
        guard !runs.isEmpty else { return [:] }
        let (athlete, paceHistory) = (athlete, paceHistory)
        // Off the main actor: each one walks its course's points.
        return await Task.detached { [runs] in
            var found: [UUID: CourseEstimate] = [:]
            for run in runs {
                found[run.plan.id] = StatisticsCalculator().courseEstimate(
                    for: run.workout, on: run.course, athlete: athlete, paceHistory: paceHistory,
                    before: run.plan.date, courseIsMinimum: run.isMinimum)
            }
            return found
        }.value
    }
}
