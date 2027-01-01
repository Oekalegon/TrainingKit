import Foundation

/// A planned future (or past-but-unreconciled) activity: a workout plus a date.
///
/// Everything else about a plan is derived, which is what lets MVP 2's plan generator emit plain
/// data rather than something bespoke.
public struct PlannedActivity: Identifiable, Sendable, Codable, Hashable {
    /// A stable identifier for this plan.
    public let id: UUID
    /// The library ``StructuredWorkout`` this plan schedules.
    public var workoutID: UUID
    /// Calendar day in the athlete's timezone.
    public var date: Date
    /// Manual override of ``TRIMPPlanEstimator``'s estimate.
    public var expectedLoadOverride: Double?
    /// Set by ``PlanReconciler`` once a completed activity is matched to this plan.
    public var completedActivityID: UUID?
    /// The micro-cycle this plan belongs to; derived from `date` when `nil`.
    public var cycleID: UUID?
    /// The ``TrainingPlan`` this belongs to. `nil` for a workout stored before plans existed (or by
    /// a store without a ``TrainingPlanStore``); ``TrainingModel`` adopts those into a plan.
    public var planID: UUID?
    /// The ``Course`` this workout is run on, or `nil` for none (IOS-156). Courses don't sync through iCloud, so a
    /// device may not have the course yet: a missing course reads as none. A plan stored without the field has none.
    public var courseID: UUID?
    /// The ``Course`` that is this workout's test segment (TRN-67): `nil` to follow its template's default, or
    /// ``noCourseID`` for none. A plan stored without the field follows the template. Read it with
    /// ``TrainingModel/testSegmentID(for:)``.
    public var testSegmentID: UUID?

    /// The ``courseID`` of a workout the athlete chose to run on no course at all (TRN-55), which is not the same as
    /// `nil`, "not set": that one takes its template's default course or its race's. It names no course, so a version
    /// that doesn't know it reads none. Read a plan's course with ``TrainingModel/courseID(for:calendar:)``.
    public static let noCourseID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
    /// Free-text instructions for this day, for what the workout's steps can't say (KIT-37), or `nil` for none. They
    /// belong to the planned day, not to the shared library workout. A plan stored without the field has none.
    public var notes: String?

    /// `notes` without surrounding white space and line breaks, or `nil` when nothing remains: how notes are stored.
    public static func normalizedNotes(_ notes: String?) -> String? {
        guard let trimmed = notes?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// Creates a planned activity.
    ///
    /// - Parameters:
    ///   - id: A stable identifier; defaults to a new random `UUID`.
    ///   - workoutID: The library ``StructuredWorkout`` this plan schedules.
    ///   - date: Calendar day in the athlete's timezone.
    ///   - expectedLoadOverride: Manual override of the estimated load.
    ///   - completedActivityID: The matched ``Activity``'s id, if already reconciled.
    ///   - cycleID: The micro-cycle this plan belongs to; derived from `date` when `nil`.
    ///   - planID: The training plan this belongs to, if any.
    ///   - courseID: The course it is run on, if any.
    ///   - testSegmentID: Its own test segment, if any.
    ///   - notes: Instructions for the day, if any; stored as ``normalizedNotes(_:)`` gives them.
    public init(
        id: UUID = UUID(),
        workoutID: UUID,
        date: Date,
        expectedLoadOverride: Double? = nil,
        completedActivityID: UUID? = nil,
        cycleID: UUID? = nil,
        planID: UUID? = nil,
        courseID: UUID? = nil,
        notes: String? = nil,
        testSegmentID: UUID? = nil
    ) {
        self.id = id
        self.workoutID = workoutID
        self.date = date
        self.expectedLoadOverride = expectedLoadOverride
        self.completedActivityID = completedActivityID
        self.cycleID = cycleID
        self.planID = planID
        self.courseID = courseID
        self.testSegmentID = testSegmentID
        self.notes = Self.normalizedNotes(notes)
    }
}
