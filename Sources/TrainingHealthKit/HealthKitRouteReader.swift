import Foundation
import TrainingCore

#if canImport(HealthKit)
import HealthKit

/// Reads the route HealthKit recorded with a workout (MAC-108): the `HKWorkoutRoute` samples
/// attached to the `HKWorkout`, read with `HKWorkoutRouteQueryDescriptor` (`HKWorkoutRouteQuery`).
///
/// ``HealthKitActivityImporter`` reads the route of each workout it imports when it is given a
/// `RouteStore`; this type is also the `ActivityRouteReading` that
/// `RouteCatchUp` uses for workouts imported before that (see
/// `RouteCatchUp/init(healthStore:activityStore:routeStore:batchSize:)`).
///
/// Needs read access to `HKSeriesType.workoutRoute()` and its parent `HKObjectType.workoutType()`,
/// both of which ``HealthKitAuthorization/readTypes`` includes. While that access hasn't been asked
/// for, every read throws, so `RouteCatchUp` doesn't mark workouts as routeless before the athlete
/// could answer. HealthKit doesn't say whether read access was *refused*, though: a refused route
/// reads as no route, so call `RouteCatchUp/forgetChecksWithoutRoute()` (or
/// `TrainingModel.forgetRouteChecks()`) after asking for access again.
public struct HealthKitRouteReader: ActivityRouteReading {
    /// How long after a workout ends a missing route still counts as "not saved yet" rather than
    /// "none": the Watch saves the route after the workout itself, so an import can see the workout
    /// before its route.
    static let routeSettlingInterval: TimeInterval = 60 * 60

    /// The types ``readRoute(activityID:source:)`` asks HealthKit's authorization status for.
    ///
    /// Routes are asked about together with workouts: HealthKit raises an Objective-C exception,
    /// which Swift can't catch and so crashes the app, for a route request without its parent
    /// workout type (MAC-108). Workouts are always asked for on a device that imports, so
    /// `.unnecessary` for the pair still means route access was asked for.
    static let accessCheckTypes: Set<HKObjectType> = [HKObjectType.workoutType(), HKSeriesType.workoutRoute()]

    private let healthStore: HKHealthStore
    private let now: @Sendable () -> Date

    /// Creates a route reader.
    ///
    /// - Parameter healthStore: The health store to read from; the caller requests authorization
    ///   first (see ``HealthKitAuthorization``).
    public init(healthStore: HKHealthStore) {
        self.init(healthStore: healthStore, now: { .now })
    }

    /// Creates a route reader that takes the current time from `now`, for tests.
    init(healthStore: HKHealthStore, now: @escaping @Sendable () -> Date) {
        self.healthStore = healthStore
        self.now = now
    }

    /// See `ActivityRouteReading/canReadRoute(for:)`: activities imported from HealthKit.
    public func canReadRoute(for source: ActivitySource) -> Bool {
        if case .healthKit = source { true } else { false }
    }

    /// See `ActivityRouteReading/readRoute(activityID:source:)`.
    ///
    /// A workout no longer in HealthKit has no route. A workout that ended less than an hour ago
    /// and has no route yet throws instead, so a `RouteCatchUp` pass tries it again
    /// later rather than remembering it as routeless before the Watch has saved the route.
    ///
    /// Throws while route access hasn't been asked for (see the type's discussion).
    public func readRoute(activityID: UUID, source: ActivitySource) async throws -> ActivityRoute? {
        guard case .healthKit(let workoutID) = source else { return nil }
        // Never routes alone: see `accessCheckTypes` (MAC-108).
        let access = try await healthStore.statusForAuthorizationRequest(toShare: [], read: Self.accessCheckTypes)
        guard access == .unnecessary else { throw RouteAccessNotRequested() }
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.workout(HKQuery.predicateForObject(with: workoutID))],
            sortDescriptors: []
        )
        guard let workout = try await descriptor.result(for: healthStore).first else { return nil }
        guard let points = try await routePoints(for: workout) else {
            if !Self.isSettled(workoutEnd: workout.endDate, asOf: now()) {
                throw RouteNotSettled()
            }
            return nil
        }
        return ActivityRoute(activityID: activityID, points: points)
    }

    /// Every valid location of `workout`'s routes, oldest first, or `nil` when it has no route (or
    /// none with a valid location). A workout paused and resumed can have several route samples;
    /// their points are joined.
    func routePoints(for workout: HKWorkout) async throws -> [RoutePoint]? {
        let routes = try await HKSampleQueryDescriptor(
            predicates: [.workoutRoute(HKQuery.predicateForObjects(from: workout))],
            sortDescriptors: [SortDescriptor(\.startDate)]
        ).result(for: healthStore)
        var points: [RoutePoint] = []
        for route in routes {
            for try await location in HKWorkoutRouteQueryDescriptor(route).results(for: healthStore) {
                if let point = RoutePoint(healthKitLocation: location) { points.append(point) }
            }
        }
        Logging.importer.debug(
            "routePoints(for:) workout \(workout.uuid, privacy: .public): \(routes.count, privacy: .public) route samples, \(points.count, privacy: .public) points"
        )
        return points.isEmpty ? nil : points
    }

    /// Whether a workout that ended at `workoutEnd` has had ``routeSettlingInterval`` for its route to
    /// be saved, at `now`: from exactly that long after its end on.
    static func isSettled(workoutEnd: Date, asOf now: Date) -> Bool {
        workoutEnd.addingTimeInterval(routeSettlingInterval) <= now
    }

    /// Thrown for a recent workout without a route yet; see ``readRoute(activityID:source:)``.
    struct RouteNotSettled: Error {}

    /// Thrown while route access hasn't been asked for; see ``readRoute(activityID:source:)``.
    struct RouteAccessNotRequested: Error {}
}
#endif
