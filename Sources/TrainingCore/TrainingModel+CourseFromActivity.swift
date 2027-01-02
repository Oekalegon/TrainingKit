import Foundation

/// Making a course from a completed activity, for hosts without a screen of their own for it (KIT-42).
extension TrainingModel {
    /// Saves a course of the activity's track: its own route, else its parts' (a joined activity), optionally only
    /// the part between two distances along it.
    ///
    /// - Parameters:
    ///   - activityID: The activity.
    ///   - name: The course's name.
    ///   - start: Where the course begins, in meters along the track; the track's start by default.
    ///   - end: Where it ends; the track's end by default.
    ///   - now: When it is made.
    /// - Returns: The course, or `nil` when there is no route to make one of on this device.
    /// - Throws: ``CourseStoreError`` as ``save(_:asOf:)-(Course,_)`` does, or whatever the stores throw.
    public func makeCourse(
        fromActivity activityID: UUID, named name: String, start: Double? = nil, end: Double? = nil, asOf now: Date = .now
    ) async throws -> Course? {
        guard let activity = try await stores.activityStore.activity(id: activityID) else { return nil }
        var routes: [ActivityRoute] = []
        if let own = try await route(activityID: activityID) {
            routes = [own]
        } else {
            for part in try await components(ofJoinedActivity: activityID) {
                if let route = try await route(activityID: part.id) { routes.append(route) }
            }
        }
        guard var course = Course.recorded(named: name, routes: routes, elevation: activity.elevationSamples, now: now)
        else { return nil }
        if start != nil || end != nil {
            course.points = course.section(from: start ?? 0, to: end ?? course.distanceMeters)
        }
        return try await save(course, asOf: now)
    }
}
