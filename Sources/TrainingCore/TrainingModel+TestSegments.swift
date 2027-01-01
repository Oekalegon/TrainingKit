import Foundation

/// A planned workout's test segment and where it lies on the workout's course (TRN-67).
public struct TestSegmentMatch: Sendable, Hashable {
    /// The segment: a ``Course`` of its own.
    public var segmentID: UUID
    /// Where on the workout's course it is run, in meters from that course's start, or `nil` when the course doesn't
    /// contain it (the athlete should choose or cut another).
    public var range: ClosedRange<Double>?
}

/// Test segments (TRN-67): the part of a course a test is performed on.
///
/// A segment is a ``Course`` of its own. A template has a default course and a default segment, and each planned workout
/// made from it can override either. A course that doesn't contain the segment chosen at the same level can't be
/// connected, so that a test isn't run past its segment.
extension TrainingModel {
    /// The default test segment of the template `plan`'s workout was made from, if it has one. Looks at the loaded
    /// ``workouts``.
    ///
    /// - Parameter plan: The planned workout.
    public func templateTestSegmentID(for plan: PlannedActivity) -> UUID? {
        guard let templateID = workouts.first(where: { $0.id == plan.workoutID })?.templateID else { return nil }
        return templateTestSegments[templateID]
    }

    /// The test segment of a planned workout: its own, or else its template's default. `nil` when neither has one, or
    /// the plan's own is ``PlannedActivity/noCourseID``. It needn't be on the plan's course; see
    /// ``testSegment(for:calendar:)``.
    ///
    /// - Parameter plan: The planned workout.
    public func testSegmentID(for plan: PlannedActivity) -> UUID? {
        if let own = plan.testSegmentID { return own == PlannedActivity.noCourseID ? nil : own }
        return templateTestSegmentID(for: plan)
    }

    /// A planned workout's test segment and where it lies on the course the workout is run on. `nil` when it has no
    /// segment; ``TestSegmentMatch/range`` is `nil` when it has no course on this device or the course doesn't contain
    /// the segment.
    ///
    /// - Parameters:
    ///   - plan: The planned workout.
    ///   - calendar: The calendar that decides what a day is.
    public func testSegment(
        for plan: PlannedActivity, calendar: Calendar = .current
    ) async throws -> TestSegmentMatch? {
        guard let segmentID = testSegmentID(for: plan) else { return nil }
        var range: ClosedRange<Double>?
        if let courseID = courseID(for: plan, calendar: calendar) {
            range = try await self.range(ofSegment: segmentID, onCourse: courseID)
        }
        return TestSegmentMatch(segmentID: segmentID, range: range)
    }

    /// Where the course `segmentID` lies on the course `courseID`, in meters from its start, or `nil` when it doesn't
    /// (or either isn't on this device). For warning the athlete while they choose.
    ///
    /// - Parameters:
    ///   - segmentID: The segment.
    ///   - courseID: The course that should contain it.
    public func range(ofSegment segmentID: UUID, onCourse courseID: UUID) async throws -> ClosedRange<Double>? {
        guard let store = stores.courseStore,
              let segment = try await store.course(id: segmentID),
              let course = try await store.course(id: courseID) else { return nil }
        return course.range(of: segment.points)
    }

    /// Cuts the part from `start` to `end` meters out of the course `courseID` and saves it as a course of its own, to
    /// use as a test segment.
    ///
    /// - Parameters:
    ///   - courseID: The course to cut from.
    ///   - start: Where the segment begins, in meters from the course's start.
    ///   - end: Where it ends.
    ///   - name: The new course's name; the course's own with " – test segment" by default.
    ///   - now: When it is made.
    /// - Returns: The segment. Set it with ``setDefaultTestSegment(_:forTemplate:asOf:)`` or
    ///   ``setTestSegment(_:forPlan:)``.
    /// - Throws: ``CourseStoreError/notFound`` without such a course, ``CourseStoreError/tooFewPoints`` when the part is
    ///   empty, ``CourseStoreError/notConfigured`` without a ``CourseStore``, or whatever the store throws.
    @discardableResult
    public func makeTestSegment(
        from courseID: UUID, start: Double, end: Double, name: String? = nil, asOf now: Date = .now
    ) async throws -> Course {
        guard let store = stores.courseStore else { throw CourseStoreError.notConfigured }
        guard let course = try await store.course(id: courseID) else { throw CourseStoreError.notFound }
        return try await save(
            Course(
                name: name ?? "\(course.name) – test segment", points: course.section(from: start, to: end),
                source: course.source
            ),
            asOf: now
        )
    }

    /// Sets the default test segment of a template, or takes it off with `nil`, and reloads ``templateTestSegments``.
    ///
    /// Allowed also when the template's default course doesn't contain it, as the athlete may be about to change the
    /// course; warn with ``range(ofSegment:onCourse:)``. As with ``setDefaultCourse(_:forTemplate:asOf:)``, done plans
    /// that followed the old segment get it as their own.
    ///
    /// - Parameters:
    ///   - segmentID: The segment, or `nil` for none.
    ///   - templateID: The test's template.
    ///   - now: When it is set.
    /// - Throws: ``CourseStoreError/notConfigured`` without a ``CourseStore``, ``CourseStoreError/notFound`` when
    ///   `segmentID` names no stored course, or whatever the store throws.
    public func setDefaultTestSegment(
        _ segmentID: UUID?, forTemplate templateID: UUID, asOf now: Date = .now
    ) async throws {
        guard let store = stores.courseStore else { throw CourseStoreError.notConfigured }
        try await checkCourseExists(segmentID)
        let previous = try await store.templateTestSegments()[templateID]
        if let previous, previous != segmentID {
            try await keepOnDonePlans(previous, \.testSegmentID, ofTemplate: templateID)
        }
        try await store.setTemplateTestSegment(segmentID, forTemplate: templateID, at: now)
        templateTestSegments = try await store.templateTestSegments()
    }

    /// Sets the test segment of the planned workout with id `planID`, and reloads ``plans``. A plan id that doesn't
    /// exist is a no-op.
    ///
    /// Allowed also when the plan's course doesn't contain it; warn with ``range(ofSegment:onCourse:)``.
    ///
    /// - Parameters:
    ///   - segmentID: The segment; `nil` to follow the template's default; or ``PlannedActivity/noCourseID`` for none.
    ///   - planID: The planned workout.
    /// - Throws: ``CourseStoreError/notFound`` when `segmentID` names no stored course, or whatever the stores throw.
    public func setTestSegment(_ segmentID: UUID?, forPlan planID: UUID) async throws {
        if segmentID != PlannedActivity.noCourseID { try await checkCourseExists(segmentID) }
        guard var plan = try await stores.planStore.plan(id: planID), plan.testSegmentID != segmentID else { return }
        plan.testSegmentID = segmentID
        try await stores.planStore.upsert([plan])
        try await reloadPlansAndRacesForCourses()
    }

    /// Throws ``CourseStoreError/testSegmentNotOnCourse`` when the course doesn't contain the segment. A segment or a
    /// course that isn't on this device can't be compared, and is let through.
    func checkTestSegment(_ segmentID: UUID?, isOnCourse courseID: UUID?) async throws {
        guard let segmentID, let courseID, let store = stores.courseStore,
              let segment = try await store.course(id: segmentID),
              let course = try await store.course(id: courseID) else { return }
        guard course.range(of: segment.points) != nil else { throw CourseStoreError.testSegmentNotOnCourse }
    }
}
