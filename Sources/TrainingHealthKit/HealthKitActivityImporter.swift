import TrainingCore
import Foundation

#if canImport(HealthKit)
import HealthKit
import WorkoutKit

/// Imports completed workouts and their heart-rate samples from HealthKit.
///
/// - `HKAnchoredObjectQueryDescriptor` on `HKWorkoutType` reports workouts added, updated, or
///   deleted since the last anchor; the anchor is archived into `ImportAnchor.data` and handed
///   back unchanged for `TrainingCore` to persist via `AthleteStore`.
/// - For each added/updated workout, a separate `HKSampleQueryDescriptor` on `heartRate` scoped to
///   the workout's `startDate...endDate` supplies its `[HeartRateSample]`. High-frequency in-workout
///   heart rate (Apple Watch, AirPods) is stored as `HKQuantitySeriesSample` series anchors rather
///   than one discrete sample per reading; any returned sample with `count > 1` is unpacked via
///   `HKQuantitySeriesSampleQueryDescriptor` to recover the individual readings.
/// - `Activity.source = .healthKit(workout.uuid)` is the stable dedupe key across re-imports, but
///   `ActivityStore.upsert(_:)` matches by `id`, not `source` — so when `activityStore` is supplied,
///   a workout already on record has its existing `id` looked up and reused, rather than every
///   reported workout (added *or* updated — HealthKit reports a modified workout back through the
///   same "added" channel) turning into a second row for the same source.
/// - When `routeStore` is supplied (MAC-108), each workout's `HKWorkoutRoute` is read too (see
///   ``HealthKitRouteReader``), stored in it under the activity's id, and its bounding box set as
///   `Activity.geographicBounds`. The route is stored as it is read, rather than returned in the
///   `ImportResult`, so a full import never holds every route in memory at once. A workout without
///   a route, or whose route can't be read, keeps the bounds of the route already stored for it, if
///   any; nothing is stored for it, and `RouteCatchUp` tries again later. A workout the athlete
///   deleted (a tombstoned source) gets no route, and a failure to store a route doesn't fail the
///   import. Use the same route store as `StoreSet.routeStore`, so `TrainingModel` can remove the
///   route of a workout it doesn't keep, and pass `activityStore` too: without it a workout gets a
///   new id on every import and its route is stored under each one.
public struct HealthKitActivityImporter: ActivityImporting {
    /// How many workouts are fetched (heart rate + existing-id lookup) concurrently during
    /// `importActivities(since:)`. See that method's doc comment for why this is bounded rather
    /// than unbounded; defaults to `8` — a conservative starting point chosen empirically rather
    /// than from any documented HealthKit concurrency limit (there isn't one), exposed here so a
    /// caller (or a test) can tune it without editing this type.
    private let maxConcurrentWorkouts: Int

    private let healthStore: HKHealthStore
    private let activityStore: (any ActivityStore)?
    private let routeStore: (any RouteStore)?

    /// Creates a HealthKit activity importer.
    ///
    /// - Parameters:
    ///   - healthStore: The health store to import from; the caller is responsible for requesting
    ///     authorization first (see ``HealthKitAuthorization``).
    ///   - activityStore: Used to look up an existing activity's `id` by source before
    ///     constructing a re-imported workout's `Activity`, so `ActivityStore.upsert(_:)` replaces
    ///     it rather than adding a duplicate. Pass `nil` only if the caller reconciles ids itself
    ///     before upserting `ImportResult.upserted`.
    ///   - maxConcurrentWorkouts: See this property's own doc comment; defaults to `8`.
    ///   - routeStore: Where each imported workout's route is stored (MAC-108); `nil`, the default,
    ///     reads no routes and leaves `Activity.geographicBounds` unset, as before routes were read.
    ///     Must be local-only storage: a route is health information.
    public init(
        healthStore: HKHealthStore,
        activityStore: (any ActivityStore)? = nil,
        maxConcurrentWorkouts: Int = 8,
        routeStore: (any RouteStore)? = nil
    ) {
        self.healthStore = healthStore
        self.activityStore = activityStore
        self.maxConcurrentWorkouts = maxConcurrentWorkouts
        self.routeStore = routeStore
    }

    /// See `ActivityImporting.importActivities(since:)`.
    ///
    /// - Throws: ``HealthKitImportError/corruptAnchor`` if `anchor` doesn't decode as an
    ///   `HKQueryAnchor`; any error HealthKit itself throws (e.g. denied authorization).
    public func importActivities(since anchor: ImportAnchor?) async throws -> ImportResult {
        let workoutAuthStatus = healthStore.authorizationStatus(for: HKObjectType.workoutType())
        Logging.importer.debug(
            "importActivities(since:) starting, anchor is \(anchor == nil ? "nil (full import)" : "set", privacy: .public), workoutType authorizationStatus \(workoutAuthStatus.rawValue, privacy: .public)"
        )

        let hkAnchor = try anchor.map(Self.decode)

        let descriptor = HKAnchoredObjectQueryDescriptor(
            predicates: [.workout()],
            anchor: hkAnchor
        )
        Logging.importer.debug("importActivities(since:) awaiting anchored workout query result...")
        let result = try await descriptor.result(for: healthStore)
        Logging.importer.debug(
            "importActivities(since:) anchored workout query returned \(result.addedSamples.count, privacy: .public) added, \(result.deletedObjects.count, privacy: .public) deleted"
        )

        // Concurrent per workout, but capped at `maxConcurrentWorkouts`: a full first import can be
        // hundreds or thousands of sessions, each needing its own heart-rate query (itself now
        // potentially several more round-trips, one per series sample — see `heartRateSamples(for:)`)
        // and, if `activityStore` is set, an existing-id lookup against a single serialized actor.
        // Launching all of them at once floods both HealthKit's query queue and that actor's mailbox
        // — in practice this manifested as the importer appearing to hang indefinitely on a full
        // historical re-sync. `mapBounded` caps how many workouts are in flight at once, keeping the
        // concurrency win the original unbounded version was going for without the fan-out that
        // caused that.
        //
        // A failed `heartRateSamples(for:)` call is caught per-workout (see `heartRateOrEmpty(for:)`)
        // rather than left to propagate: with the extra per-series round-trips this PR adds, a single
        // transient HealthKit error would otherwise abort the *entire* import via `mapBounded`'s
        // task-group semantics, discarding every already-fetched workout. `existingIDTask` still
        // propagates on failure — a persistence-layer error is a different, less transient class of
        // problem than one workout's heart-rate query timing out.
        let activities = try await mapBounded(result.addedSamples, maxConcurrent: maxConcurrentWorkouts) { workout in
            async let heartRateTask = self.heartRateOrEmpty(for: workout)
            async let speedTask = self.speedOrEmpty(for: workout)
            async let existingIDTask = self.activityStore?.activity(source: .healthKit(workout.uuid))?.id
            async let scheduledPlanIDTask = self.scheduledPlanID(for: workout)
            async let routePointsTask = self.routePointsOrNil(for: workout)
            let heartRate = await heartRateTask
            let speed = await speedTask
            let scheduledPlanID = await scheduledPlanIDTask
            let routePoints = await routePointsTask
            let existingID = try await existingIDTask
            var activity = Activity(
                healthKitWorkout: workout, heartRate: heartRate, speed: speed, existingID: existingID,
                scheduledPlanID: scheduledPlanID
            )
            if let routeStore = self.routeStore {
                activity.geographicBounds = await self.storeRouteOrKeepBounds(routePoints, of: activity, in: routeStore)
            }
            return activity
        }

        let deletedSources = result.deletedObjects.map { ActivitySource.healthKit($0.uuid) }
        let newAnchor = try Self.encode(result.newAnchor)

        return ImportResult(upserted: activities, deletedSources: deletedSources, anchor: newAnchor)
    }

    /// The id of the scheduled `WorkoutPlan` `workout` was started from (MVP2-120), or `nil` for a
    /// workout that wasn't started from one. With per-plan ids (`WorkoutKitBridge`) that id is the
    /// `PlannedActivity`'s own.
    ///
    /// A failed lookup is caught and logged, like ``heartRateOrEmpty(for:)``: the workout is still
    /// imported, just matched to its plan by the same-day heuristic instead.
    private func scheduledPlanID(for workout: HKWorkout) async -> UUID? {
        do {
            return try await workout.workoutPlan?.id
        } catch {
            Logging.importer.error(
                "workoutPlan lookup failed for workout \(workout.uuid, privacy: .public): \(String(describing: error), privacy: .public); matching it to a plan by day and sport instead"
            )
            return nil
        }
    }

    /// The route's points (see ``HealthKitRouteReader/routePoints(for:)``), or `nil` when there is no
    /// route store to keep them in, the workout has no route, or reading it failed: like
    /// ``heartRateOrEmpty(for:)``, a failure is logged rather than thrown, so the workout still imports.
    private func routePointsOrNil(for workout: HKWorkout) async -> [RoutePoint]? {
        guard routeStore != nil else { return nil }
        do {
            return try await HealthKitRouteReader(healthStore: healthStore).routePoints(for: workout)
        } catch {
            Logging.importer.error(
                "route read failed for workout \(workout.uuid, privacy: .public): \(String(describing: error), privacy: .public); continuing without its route"
            )
            return nil
        }
    }

    /// ``storeRoute(_:of:in:)``, except that a workout the athlete deleted (a tombstoned source,
    /// which `TrainingModel` won't store) gets no route, and a failure is logged rather than thrown,
    /// like a failed route read: the workout still imports, without bounds, and
    /// `RouteCatchUp` stores its route later.
    private func storeRouteOrKeepBounds(_ points: [RoutePoint]?, of activity: Activity, in routeStore: any RouteStore) async -> GeographicBounds? {
        do {
            if let activityStore, try await !activityStore.tombstonedSources(among: [activity.source]).isEmpty {
                return nil
            }
            return try await Self.storeRoute(points, of: activity, in: routeStore)
        } catch {
            Logging.importer.error(
                "storing the route of workout \(String(describing: activity.source), privacy: .public) failed: \(String(describing: error), privacy: .public); continuing without it"
            )
            return nil
        }
    }

    /// Stores the route read for `activity`, and returns the bounds the activity should carry: the
    /// new route's, or when none was read, those of the route already stored for it (a re-import
    /// whose route read failed keeps its bounds).
    static func storeRoute(_ points: [RoutePoint]?, of activity: Activity, in routeStore: any RouteStore) async throws -> GeographicBounds? {
        guard let points else {
            return try await routeStore.route(activityID: activity.id)?.geographicBounds
        }
        let route = ActivityRoute(activityID: activity.id, points: points)
        try await routeStore.saveRoute(route)
        return route.geographicBounds
    }

    /// Like ``heartRateSamples(for:)``, but a failed query is caught and logged rather than thrown,
    /// returning an empty array instead — see the doc comment on `importActivities(since:)`'s task
    /// group for why per-workout heart-rate failures are isolated rather than aborting the import.
    private func heartRateOrEmpty(for workout: HKWorkout) async -> [HeartRateSample] {
        do {
            return try await heartRateSamples(for: workout)
        } catch {
            Logging.importer.error(
                "heartRateSamples(for:) failed for workout \(workout.uuid, privacy: .public): \(String(describing: error), privacy: .public); continuing with no heart-rate data for this workout"
            )
            return []
        }
    }

    /// The workout's speed, averaged over ``speedWindowSeconds``-long windows (MVP2-146): running speed
    /// for most sports, cycling speed for a ride, none for sports that record neither (swimming,
    /// strength). Like ``heartRateOrEmpty(for:)`` a failed query is caught and logged, so a workout
    /// without speed still imports.
    private func speedOrEmpty(for workout: HKWorkout) async -> [SpeedSample] {
        let type = HKQuantityType(workout.workoutActivityType == .cycling ? .cyclingSpeed : .runningSpeed)
        do {
            let readings = try await readings(of: type, unit: SpeedSample.speedUnit, in: workout)
            return readings.map { SpeedSample(time: $0.time, metersPerSecond: $0.value) }
                .downsampled(everySeconds: Self.speedWindowSeconds)
        } catch {
            Logging.importer.error(
                "speed samples failed for workout \(workout.uuid, privacy: .public): \(String(describing: error), privacy: .public); continuing with no speed data for this workout"
            )
            return []
        }
    }

    /// How long a window the stored speed is averaged over.
    static let speedWindowSeconds: TimeInterval = 5

    /// Every reading of `type` during `workout`, series unpacked, in time order.
    private func readings(of type: HKQuantityType, unit: HKUnit, in workout: HKWorkout) async throws -> [(time: Date, value: Double)] {
        let predicate = HKQuery.predicateForSamples(withStart: workout.startDate, end: workout.endDate)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: type, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate)]
        )
        let samples = try await descriptor.result(for: healthStore)
        Logging.importer.debug(
            """
            readings(of:in:) \(type.identifier, privacy: .public) workout \(workout.uuid, privacy: .public) \
            window \(workout.startDate, privacy: .public)...\(workout.endDate, privacy: .public) \
            source \(workout.sourceRevision.source.bundleIdentifier, privacy: .public) \
            returned \(samples.count, privacy: .public) samples, \
            first \(String(describing: samples.first?.startDate), privacy: .public) \
            last \(String(describing: samples.last?.startDate), privacy: .public)
            """
        )
        // A sample whose `count` is > 1 is a series anchor (e.g. Apple Watch/AirPods' high-frequency
        // in-workout heart rate or speed): its own `.quantity`/`.startDate` are just the series'
        // bookkeeping, and the actual per-reading values must be unpacked via
        // `HKQuantitySeriesSampleQueryDescriptor`.
        var result: [(time: Date, value: Double)] = []
        result.reserveCapacity(samples.count)
        for sample in samples {
            if sample.count > 1 {
                let series = HKQuantitySeriesSampleQueryDescriptor(
                    predicate: .quantitySample(type: type, predicate: HKQuery.predicateForObject(with: sample.uuid))
                )
                for try await reading in series.results(for: healthStore) {
                    result.append((reading.dateInterval.start, reading.quantity.doubleValue(for: unit)))
                }
            } else {
                result.append((sample.startDate, sample.quantity.doubleValue(for: unit)))
            }
        }
        result.sort { $0.time < $1.time }
        return result
    }

    private func heartRateSamples(for workout: HKWorkout) async throws -> [HeartRateSample] {
        try await readings(of: HKQuantityType(.heartRate), unit: HeartRateSample.heartRateUnit, in: workout)
            .map { HeartRateSample(time: $0.time, bpm: $0.value) }
    }

    private static func encode(_ anchor: HKQueryAnchor) throws -> ImportAnchor {
        let data = try NSKeyedArchiver.archivedData(withRootObject: anchor, requiringSecureCoding: true)
        return ImportAnchor(data: data)
    }

    private static func decode(_ anchor: ImportAnchor) throws -> HKQueryAnchor {
        guard let decoded = try NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: anchor.data) else {
            throw HealthKitImportError.corruptAnchor
        }
        return decoded
    }
}
#endif
