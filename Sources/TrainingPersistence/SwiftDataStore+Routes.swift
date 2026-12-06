import Foundation
import SwiftData
import TrainingCore

/// The ``RouteStore`` conformance (MAC-108): routes in ``ActivityRouteRecord``, the "checked without
/// a route" marks in ``RoutelessActivityRecord``, both in the local-only store.
extension SwiftDataStore: RouteStore {
    /// See `RouteStore/saveRoute(_:)`.
    public func saveRoute(_ route: ActivityRoute) async throws {
        if let existing = try fetchRouteRecord(activityID: route.activityID) {
            existing.update(from: route)
        } else {
            modelContext.insert(ActivityRouteRecord(route: route))
        }
        try deleteRoutelessMarks(activityIDs: [route.activityID])
        try modelContext.save()
    }

    /// See `RouteStore/route(activityID:)`.
    public func route(activityID: UUID) async throws -> ActivityRoute? {
        try fetchRouteRecord(activityID: activityID)?.toRoute()
    }

    /// See `RouteStore/activityIDsWithRoute()`. Reads the id column only, never a payload.
    public func activityIDsWithRoute() async throws -> Set<UUID> {
        var descriptor = FetchDescriptor<ActivityRouteRecord>()
        descriptor.propertiesToFetch = [\.activityID]
        return Set(try modelContext.fetch(descriptor).map(\.activityID))
    }

    /// See `RouteStore/deleteRoute(activityID:)`.
    public func deleteRoute(activityID: UUID) async throws {
        try deleteRouteRecords(activityIDs: [activityID])
        try modelContext.save()
    }

    /// See `RouteStore/activityIDsCheckedWithoutRoute()`.
    public func activityIDsCheckedWithoutRoute() async throws -> Set<UUID> {
        Set(try modelContext.fetch(FetchDescriptor<RoutelessActivityRecord>()).map(\.activityID))
    }

    /// See `RouteStore/markCheckedWithoutRoute(_:)`.
    public func markCheckedWithoutRoute(_ activityIDs: Set<UUID>) async throws {
        guard !activityIDs.isEmpty else { return }
        let skipped = try await activityIDsWithRoute().union(activityIDsCheckedWithoutRoute())
        let now = Date.now
        for id in activityIDs where !skipped.contains(id) {
            modelContext.insert(RoutelessActivityRecord(activityID: id, checkedAt: now))
        }
        try modelContext.save()
    }

    /// Deletes the routes and "checked without a route" marks of these activities, without saving:
    /// the activity deletes call it so an activity's route goes with it, in the same save.
    func forgetRoutes(activityIDs: [UUID]) throws {
        try deleteRouteRecords(activityIDs: activityIDs)
        try deleteRoutelessMarks(activityIDs: activityIDs)
    }

    private func fetchRouteRecord(activityID: UUID) throws -> ActivityRouteRecord? {
        let descriptor = FetchDescriptor<ActivityRouteRecord>(predicate: #Predicate { $0.activityID == activityID })
        return try modelContext.fetch(descriptor).first
    }

    private func deleteRouteRecords(activityIDs: [UUID]) throws {
        guard !activityIDs.isEmpty else { return }
        let descriptor = FetchDescriptor<ActivityRouteRecord>(predicate: #Predicate { activityIDs.contains($0.activityID) })
        for record in try modelContext.fetch(descriptor) {
            modelContext.delete(record)
        }
    }

    private func deleteRoutelessMarks(activityIDs: [UUID]) throws {
        guard !activityIDs.isEmpty else { return }
        let descriptor = FetchDescriptor<RoutelessActivityRecord>(predicate: #Predicate { activityIDs.contains($0.activityID) })
        for record in try modelContext.fetch(descriptor) {
            modelContext.delete(record)
        }
    }
}
