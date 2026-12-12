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

    /// Deletes the course with id `id`, takes it off every planned workout and race that had it (at any date, not only
    /// the loaded range), and reloads ``courses``, ``plans`` and ``races``. The deletion is remembered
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
        let plansWithIt = try await stores.planStore.plans(in: everything).filter { $0.courseID == id }
        if !plansWithIt.isEmpty {
            try await stores.planStore.upsert(plansWithIt.map { plan in
                var plan = plan
                plan.courseID = nil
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
        try await store.deleteCourse(id: id, at: now)
        try await reloadCourses()
        try await reloadPlansAndRacesForCourses()
    }

    /// Sets the course of the planned workout with id `planID`, or takes it off with `nil`, and reloads ``plans``.
    /// Changes nothing else about the plan, so no load is recomputed. A plan id that doesn't exist is a no-op.
    ///
    /// - Parameters:
    ///   - courseID: The course, or `nil` for none.
    ///   - planID: The planned workout.
    /// - Throws: ``CourseStoreError/notFound`` when `courseID` names no stored course (only checked when there is a
    ///   ``CourseStore``), or whatever the stores throw.
    public func setCourse(_ courseID: UUID?, forPlan planID: UUID) async throws {
        try await checkCourseExists(courseID)
        guard var plan = try await stores.planStore.plan(id: planID), plan.courseID != courseID else { return }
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

    /// The course a planned workout is run on: its own, or else that of a race on the same calendar day (the race-day
    /// workout shows the race's course; with several races that day, the most important one with a course). `nil` when
    /// neither has one. Looks at the loaded ``races`` only, and doesn't
    /// check that the course is on this device.
    ///
    /// - Parameters:
    ///   - plan: The planned workout.
    ///   - calendar: The calendar that decides what a day is.
    public func courseID(for plan: PlannedActivity, calendar: Calendar = .current) -> UUID? {
        if let own = plan.courseID { return own }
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
    private func checkCourseExists(_ courseID: UUID?) async throws {
        guard let courseID, let store = stores.courseStore else { return }
        guard try await store.course(id: courseID) != nil else { throw CourseStoreError.notFound }
    }

    /// Reloads ``plans`` and ``races`` in the loaded range, when one is loaded. A course changes neither load nor
    /// metrics, so nothing is recomputed.
    private func reloadPlansAndRacesForCourses() async throws {
        guard let range = loadedRange else { return }
        plans = try await stores.activePlannedActivities(in: range)
        races = try await stores.raceStore.races(in: range)
    }
}
