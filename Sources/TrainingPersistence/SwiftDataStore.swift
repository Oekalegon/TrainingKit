import TrainingCore
import Foundation
import SwiftData

/// SwiftData-backed implementation of the Core store protocols, sharing one `ModelContainer`.
///
/// A single actor conforming to all of them at once, for the same reason as `InMemoryStore`:
/// Swift can't satisfy identically-shaped requirements from different protocols with different
/// implementations on one conforming type, hence the distinct `deletePlan`/`deleteWorkout`/
/// `deleteCycle` names rather than one shared `delete(id:)`.
///
/// `@ModelActor` synthesizes the `modelContainer`/`modelExecutor` and the `init(modelContainer:)`
/// this type is created with; `modelContext` (used throughout below) comes from the `ModelActor`
/// protocol it conforms to.
///
/// Every query but `activities(in:)` fetches every row of the relevant model type and
/// filters/decodes in Swift, exactly mirroring `InMemoryStore`'s in-memory filtering —
/// deliberately simple rather than pushing range/dedupe predicates into SwiftData, since a
/// `#Predicate` can't inspect fields inside an opaque `Data` payload anyway (see
/// ``ActivityRecord``). Fine at the data volumes those tables produce; worth revisiting with
/// indexed date fields if profiling ever shows otherwise. `activities(in:)` is the one query that
/// already needed this: see its doc comment below.
@ModelActor
public actor SwiftDataStore: ActivityStore, PlanStore, WorkoutLibraryStore, CycleStore, RaceStore, GoalStore,
    WorkoutTemplateStore, ShoeStore, AthleteStore, FitnessMetricsCacheStore, TrainingPlanStore {
    // MARK: ActivityStore

    /// See `ActivityStore/activities(in:)`.
    ///
    /// Unlike the other `in:`-range queries below, this pushes the range into the fetch predicate
    /// against `ActivityRecord.start` rather than fetching every row and filtering in Swift — the
    /// activity table is large enough (years of imported history) that decoding every `payload` on
    /// every call is a measurable cost the other, smaller tables don't have.
    public func activities(in range: ClosedRange<Date>) async throws -> [Activity] {
        try activityRecords(in: range).map { try $0.toActivity() }
    }

    /// See `ActivityStore/latestActivityStart()`. Fetches the one newest record and reads no payload.
    public func latestActivityStart() async throws -> Date? {
        var descriptor = FetchDescriptor<ActivityRecord>(sortBy: [SortDescriptor(\.start, order: .reverse)])
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first?.start
    }

    /// See `ActivityStore/powerEffortActivities(in:)`.
    ///
    /// Decodes only the identity, sport, power source and power efforts of each record's payload, so no samples are
    /// built.
    public func powerEffortActivities(in range: ClosedRange<Date>) async throws -> [Activity] {
        try activityRecords(in: range).compactMap { try $0.toPowerEffortActivity() }
    }

    /// See `ActivityStore/bestEffortActivities(in:)`.
    ///
    /// Decodes only the identity, sport and best efforts of each record's payload, so no samples are built.
    public func bestEffortActivities(in range: ClosedRange<Date>) async throws -> [Activity] {
        try activityRecords(in: range).compactMap { try $0.toBestEffortActivity() }
    }

    /// See `ActivityStore/activityListItems(in:)`.
    ///
    /// Decodes only the summary fields of each record's payload, so the heart-rate and speed
    /// samples are never built.
    public func activityListItems(in range: ClosedRange<Date>) async throws -> [ActivityListItem] {
        try activityRecords(in: range).map { try $0.toListItem() }
    }

    /// The records `activities(in:)` shows for `range`: those starting in it, minus pieces hidden by
    /// a join, plus each join with a piece in it.
    private func activityRecords(in range: ClosedRange<Date>) throws -> [ActivityRecord] {
        let lowerBound = range.lowerBound
        let upperBound = range.upperBound
        let descriptor = FetchDescriptor<ActivityRecord>(
            predicate: #Predicate { $0.start >= lowerBound && $0.start <= upperBound }
        )
        let inRange = try modelContext.fetch(descriptor)

        // The join table is tiny (one row per joined session), so it's read whole rather than
        // predicated — same reasoning as the tombstone table in `upsert(_:)`.
        let joins = try joinComponentIDs()
        guard !joins.isEmpty else { return inRange }

        let hidden = Set(joins.values.joined())
        let inRangeIDs = Set(inRange.map(\.id))
        var records = inRange.filter { !hidden.contains($0.id) }
        // A joined activity starts at its earliest component, so a range starting between two
        // components would otherwise show the later piece alone: include the join whenever any
        // component is in range, even though the join's own `start` isn't.
        for (joinID, componentIDs) in joins where !inRangeIDs.contains(joinID) {
            guard componentIDs.contains(where: inRangeIDs.contains), let record = try fetchActivityRecord(id: joinID)
            else { continue }
            records.append(record)
        }
        return records
    }

    /// See `ActivityStore/upsert(_:)`.
    ///
    /// Looks up every existing record with one fetch of the whole table, rather than one fetch
    /// per incoming activity — for an import of hundreds or thousands of activities (a full
    /// HealthKit history import, say), N individual fetches each pay their own query overhead,
    /// while one fetch plus an in-memory dictionary lookup does not. Every newly inserted record
    /// is added to that same dictionary as it's created, so two incoming activities that share an
    /// id neither of which is in the store yet still resolve to a single row (update, not a second
    /// insert) — matching what a live per-item fetch would have found, and what `ActivityRecord`'s
    /// own doc comment promises about uniqueness-by-id.
    ///
    /// Also indexes existing records by `sourceKey` (skipping sources with no natural key, e.g.
    /// `.manual`/`.testing`; see ``ActivitySource/hasNaturalKey``) so an incoming activity whose
    /// source already belongs to a *different* stored id deletes that stale record instead of
    /// leaving it behind as a duplicate — see ``ActivityStore/upsert(_:)``'s doc comment for why
    /// this defense-in-depth exists alongside the primary id match.
    public func upsert(_ activities: [Activity]) async throws {
        var recordsByID: [UUID: ActivityRecord] = [:]
        var recordsBySourceKey: [String: ActivityRecord] = [:]
        let keysWithoutNaturalKey = ActivitySource.keysWithoutNaturalKey
        for record in try modelContext.fetch(FetchDescriptor<ActivityRecord>()) {
            recordsByID[record.id] = record
            if !keysWithoutNaturalKey.contains(record.sourceKey) {
                recordsBySourceKey[record.sourceKey] = record
            }
        }

        // Indexed the same way as `recordsBySourceKey` above (one fetch of the whole,
        // expected-tiny tombstone table, not one per incoming activity) so an activity being
        // upserted here clears its own tombstone, if any — see ``tombstonedSources(among:)``.
        var tombstonesBySourceKey: [String: DeletedActivitySourceRecord] = [:]
        for tombstone in try modelContext.fetch(FetchDescriptor<DeletedActivitySourceRecord>()) {
            tombstonesBySourceKey[tombstone.sourceKey] = tombstone
        }

        for activity in activities.lazy.map(\.withBestEfforts) {
            let sourceKey = activity.source.persistenceKey
            if !keysWithoutNaturalKey.contains(sourceKey), let stale = recordsBySourceKey[sourceKey], stale.id != activity.id {
                modelContext.delete(stale)
                recordsByID.removeValue(forKey: stale.id)
            }
            if let tombstone = tombstonesBySourceKey.removeValue(forKey: sourceKey) {
                modelContext.delete(tombstone)
            }

            let record: ActivityRecord
            if let existing = recordsByID[activity.id] {
                try existing.update(from: activity)
                record = existing
            } else {
                record = try ActivityRecord(activity: activity)
                modelContext.insert(record)
            }
            recordsByID[activity.id] = record
            if !keysWithoutNaturalKey.contains(sourceKey) {
                recordsBySourceKey[sourceKey] = record
            }
        }
        try modelContext.save()
    }

    /// See `ActivityStore/backfillBestEfforts()`.
    ///
    /// Works through the table in batches, saving each and letting other calls in between them, so
    /// reads aren't held up and an interrupted run keeps what it did. A record that can't be decoded
    /// is logged and skipped.
    public func backfillBestEfforts() async throws -> Int {
        var descriptor = FetchDescriptor<ActivityRecord>()
        descriptor.propertiesToFetch = [\.id]
        let ids = try modelContext.fetch(descriptor).map(\.id)
        let batchSize = 25
        var count = 0
        for first in stride(from: 0, to: ids.count, by: batchSize) {
            // Fetched again for each batch: a record may have been deleted while another call ran.
            let batch = Array(ids[first..<min(first + batchSize, ids.count)])
            let records = try modelContext.fetch(FetchDescriptor<ActivityRecord>(predicate: #Predicate { batch.contains($0.id) }))
            for record in records {
                do {
                    guard try record.lacksBestEfforts() else { continue }
                    try record.update(from: record.toActivity().withBestEfforts)
                    count += 1
                } catch {
                    Logging.persistence.error("Best efforts: skipped activity \(record.id): \(error)")
                }
            }
            try modelContext.save()
            await Task.yield()
        }
        return count
    }

    /// See `ActivityStore/workoutsWithoutWeather()`. Reads the table in batches, letting other calls in between
    /// them. A record that can't be decoded is left out.
    public func workoutsWithoutWeather() async throws -> [UUID: UUID] {
        var descriptor = FetchDescriptor<ActivityRecord>()
        descriptor.propertiesToFetch = [\.id]
        var result: [UUID: UUID] = [:]
        try await inBatches(of: modelContext.fetch(descriptor).map(\.id)) { records in
            for record in records {
                guard case .healthKit(let workoutID)? = ActivitySource(persistenceKey: record.sourceKey),
                      (try? record.lacksWeather()) == true else { continue }
                result[workoutID] = record.id
            }
        }
        return result
    }

    /// See `ActivityStore/setWeather(_:)`. Saves in batches, so an interrupted run keeps what it did.
    public func setWeather(_ weather: [UUID: Weather]) async throws -> Int {
        var count = 0
        try await inBatches(of: Array(weather.keys)) { records in
            for record in records {
                do {
                    var activity = try record.toActivity()
                    activity.weather = weather[record.id]
                    try record.update(from: activity)
                    count += 1
                } catch {
                    Logging.persistence.error("Weather: skipped activity \(record.id): \(error)")
                }
            }
        }
        return count
    }

    /// See `ActivityStore/activitiesMissingSeries()`. Reads which series each payload holds, not the samples.
    public func activitiesMissingSeries() async throws -> [MissingSeries] {
        var descriptor = FetchDescriptor<ActivityRecord>()
        descriptor.propertiesToFetch = [\.id]
        var result: [MissingSeries] = []
        try await inBatches(of: modelContext.fetch(descriptor).map(\.id)) { records in
            for record in records {
                guard let source = ActivitySource(persistenceKey: record.sourceKey),
                      let missing = try? record.missingSeries(),
                      missing.elevation || missing.cadence || missing.runningDynamics || missing.power else { continue }
                result.append(MissingSeries(
                    activityID: record.id, source: source, start: record.start,
                    lacksElevation: missing.elevation, lacksCadence: missing.cadence,
                    lacksRunningDynamics: missing.runningDynamics, lacksPower: missing.power
                ))
            }
        }
        return result
    }

    /// See `ActivityStore/setSeries(_:)`. Saves in batches, so an interrupted run keeps what it did.
    public func setSeries(_ updates: [UUID: SeriesUpdate]) async throws -> Int {
        var count = 0
        try await inBatches(of: Array(updates.keys)) { records in
            for record in records {
                guard let update = updates[record.id] else { continue }
                do {
                    var activity = try record.toActivity()
                    activity.apply(update)
                    try record.update(from: activity)
                    count += 1
                } catch {
                    Logging.persistence.error("Series: skipped activity \(record.id): \(error)")
                }
            }
        }
        return count
    }

    /// See `ActivityStore/workoutsWithoutHeartRateSensors()`. Reads the table in batches, letting other calls in
    /// between them. A record that can't be decoded is left out.
    public func workoutsWithoutHeartRateSensors() async throws -> [UUID: UUID] {
        var descriptor = FetchDescriptor<ActivityRecord>()
        descriptor.propertiesToFetch = [\.id]
        var result: [UUID: UUID] = [:]
        try await inBatches(of: modelContext.fetch(descriptor).map(\.id)) { records in
            for record in records {
                guard case .healthKit(let workoutID)? = ActivitySource(persistenceKey: record.sourceKey),
                      (try? record.lacksHeartRateSensor()) == true else { continue }
                result[workoutID] = record.id
            }
        }
        return result
    }

    /// See `ActivityStore/setHeartRateSensors(_:)`. Saves in batches, so an interrupted run keeps what it did.
    public func setHeartRateSensors(_ sensors: [UUID: [HeartRateSensor]]) async throws -> Int {
        var count = 0
        try await inBatches(of: Array(sensors.keys)) { records in
            for record in records {
                do {
                    var activity = try record.toActivity()
                    activity.heartRateSensors = sensors[record.id]
                    try record.update(from: activity)
                    count += 1
                } catch {
                    Logging.persistence.error("Heart rate sensor: skipped activity \(record.id): \(error)")
                }
            }
        }
        return count
    }

    /// Hands the records with these ids to `body` a batch at a time, saving after each and letting other calls in.
    /// Each batch is fetched when its turn comes, as a record may have been deleted while another call ran.
    private func inBatches(of ids: [UUID], _ body: ([ActivityRecord]) -> Void) async throws {
        let batchSize = 25
        for first in stride(from: 0, to: ids.count, by: batchSize) {
            let batch = Array(ids[first..<min(first + batchSize, ids.count)])
            body(try modelContext.fetch(FetchDescriptor<ActivityRecord>(predicate: #Predicate { batch.contains($0.id) })))
            try modelContext.save()
            await Task.yield()
        }
    }

    /// See `ActivityStore/activity(source:)`.
    public func activity(source: ActivitySource) async throws -> Activity? {
        try fetchActivityRecord(source: source)?.toActivity()
    }

    /// See `ActivityStore/activitySources()`. Reads the id, source and start columns only, never a
    /// payload. A record whose source key can't be read is left out.
    public func activitySources() async throws -> [ActivitySourceEntry] {
        var descriptor = FetchDescriptor<ActivityRecord>(sortBy: [SortDescriptor(\.start, order: .reverse)])
        descriptor.propertiesToFetch = [\.id, \.sourceKey, \.start]
        return try modelContext.fetch(descriptor).compactMap { record in
            ActivitySource(persistenceKey: record.sourceKey).map { ActivitySourceEntry(id: record.id, source: $0, start: record.start) }
        }
    }

    /// See `ActivityStore/activity(id:)`.
    public func activity(id: UUID) async throws -> Activity? {
        try fetchActivityRecord(id: id)?.toActivity()
    }

    /// See `ActivityStore/activities(ids:)`.
    public func activities(ids: [UUID]) async throws -> [UUID: Activity] {
        guard !ids.isEmpty else { return [:] }
        let descriptor = FetchDescriptor<ActivityRecord>(predicate: #Predicate { ids.contains($0.id) })
        var result: [UUID: Activity] = [:]
        for record in try modelContext.fetch(descriptor) {
            result[record.id] = try record.toActivity()
        }
        return result
    }

    /// See `ActivityStore/deleteActivity(source:)`. Deletes the activity's route too (see `RouteStore`).
    public func deleteActivity(source: ActivitySource) async throws {
        guard let record = try fetchActivityRecord(source: source) else { return }
        // A piece removed at its origin dissolves any join it belongs to, so the surviving pieces
        // reappear rather than staying folded into a session that no longer exists as recorded.
        let removedID = record.id
        for (joinID, componentIDs) in try joinComponentIDs() where componentIDs.contains(removedID) {
            try deleteJoinRecords(joinID: joinID)
            if let joined = try fetchActivityRecord(id: joinID) { modelContext.delete(joined) }
        }
        try forgetRoutes(activityIDs: [removedID])
        modelContext.delete(record)
        try modelContext.save()
    }

    /// See `ActivityStore/deleteActivity(id:)`. Deletes the activity's route too, and those of the
    /// join pieces deleted with it (see `RouteStore`).
    public func deleteActivity(id: UUID) async throws {
        guard let record = try fetchActivityRecord(id: id) else { return }
        // Deleting a joined activity deletes its components too (each tombstoned below).
        if let componentIDs = try joinComponentIDs()[id] {
            try deleteJoinRecords(joinID: id)
            // Pieces another join still uses stay, so deleting one of two overlapping joins (e.g.
            // the same session joined independently on two devices) can't take the other's data.
            let stillJoined = Set(try joinComponentIDs().values.joined())
            for componentID in componentIDs where !stillJoined.contains(componentID) {
                guard let component = try fetchActivityRecord(id: componentID) else { continue }
                if !ActivitySource.keysWithoutNaturalKey.contains(component.sourceKey) {
                    try tombstone(sourceKey: component.sourceKey)
                }
                try forgetRoutes(activityIDs: [componentID])
                modelContext.delete(component)
            }
        }
        if !ActivitySource.keysWithoutNaturalKey.contains(record.sourceKey) {
            try tombstone(sourceKey: record.sourceKey)
        }
        try forgetRoutes(activityIDs: [id])
        modelContext.delete(record)
        try modelContext.save()
    }

    /// See `ActivityStore/tombstonedSources(among:)`.
    public func tombstonedSources(among sources: [ActivitySource]) async throws -> Set<ActivitySource> {
        guard !sources.isEmpty else { return [] }
        var sourceByKey: [String: ActivitySource] = [:]
        for source in sources {
            sourceByKey[source.persistenceKey] = source
        }
        let keys = Set(sourceByKey.keys)
        let descriptor = FetchDescriptor<DeletedActivitySourceRecord>(
            predicate: #Predicate { keys.contains($0.sourceKey) }
        )
        let tombstonedKeys = try modelContext.fetch(descriptor).map(\.sourceKey)
        return Set(tombstonedKeys.compactMap { sourceByKey[$0] })
    }

    /// Records a tombstone for `sourceKey`, if one doesn't already exist.
    private func tombstone(sourceKey: String) throws {
        let descriptor = FetchDescriptor<DeletedActivitySourceRecord>(
            predicate: #Predicate { $0.sourceKey == sourceKey }
        )
        guard try modelContext.fetch(descriptor).isEmpty else { return }
        modelContext.insert(DeletedActivitySourceRecord(sourceKey: sourceKey, deletedAt: .now))
    }

    /// Deletes every activity in this store, returning how many were removed.
    ///
    /// Not part of `ActivityStore` — no Core protocol needs a bulk-clear operation, and no shipped
    /// app should either. Exists only for `TestApps/HealthKitHarness`/`PersistenceHarness` to reset
    /// between manual test runs (via `@testable import TrainingPersistence`), and for tests here —
    /// deliberately `internal`, not `public`, so it can't become a real button in a real app by
    /// accident. Activities live in the local-only store (MVP2-131), so nothing here reaches iCloud.
    @discardableResult
    func deleteAllActivities() async throws -> Int {
        let records = try modelContext.fetch(FetchDescriptor<ActivityRecord>())
        for record in records {
            modelContext.delete(record)
        }
        try modelContext.delete(model: WorkoutTrackRecord.self)
        try modelContext.delete(model: WorkoutTracklessRecord.self)
        try modelContext.save()
        return records.count
    }

    /// See `ActivityStore/deduplicateActivities()`. See `ActivityDeduplication.ordered(_:)` for
    /// which duplicate is kept — deciding that means decoding every candidate's `payload` (the
    /// heart-rate samples it compares on aren't stored as their own queryable column), but a
    /// duplicate group is expected to be tiny (a handful of rows at most), so this is cheap.
    @discardableResult
    public func deduplicateActivities() async throws -> [Activity] {
        let keysWithoutNaturalKey = ActivitySource.keysWithoutNaturalKey
        var bySourceKey: [String: [ActivityRecord]] = [:]
        for record in try modelContext.fetch(FetchDescriptor<ActivityRecord>())
        where !keysWithoutNaturalKey.contains(record.sourceKey) {
            bySourceKey[record.sourceKey, default: []].append(record)
        }

        var removed: [Activity] = []
        for group in bySourceKey.values where group.count > 1 {
            let decoded = try group.map { (record: $0, activity: try $0.toActivity()) }
            let keptID = ActivityDeduplication.ordered(decoded.map(\.activity)).first?.id
            for pair in decoded where pair.activity.id != keptID {
                removed.append(pair.activity)
                try forgetRoutes(activityIDs: [pair.activity.id])
                modelContext.delete(pair.record)
            }
        }
        if !removed.isEmpty {
            try modelContext.save()
        }
        return removed.sorted { $0.start < $1.start }
    }

    func fetchActivityRecord(id: UUID) throws -> ActivityRecord? {
        let descriptor = FetchDescriptor<ActivityRecord>(predicate: #Predicate { $0.id == id })
        return try modelContext.fetch(descriptor).first
    }

    private func fetchActivityRecord(source: ActivitySource) throws -> ActivityRecord? {
        let key = source.persistenceKey
        let descriptor = FetchDescriptor<ActivityRecord>(predicate: #Predicate { $0.sourceKey == key })
        return try modelContext.fetch(descriptor).first
    }

    // MARK: PlanStore

    /// See `PlanStore/plans(in:)`.
    public func plans(in range: ClosedRange<Date>) async throws -> [PlannedActivity] {
        try modelContext.fetch(FetchDescriptor<PlannedActivityRecord>())
            .map { try $0.toPlan() }
            .filter { range.contains($0.date) }
    }

    /// See `PlanStore/upsert(_:)`. See ``upsert(_:)`` (`ActivityStore`'s) for why this looks up
    /// every existing record with one fetch rather than one fetch per incoming plan, and why newly
    /// inserted records are added back into that lookup as they're created.
    public func upsert(_ plans: [PlannedActivity]) async throws {
        var recordsByID: [UUID: PlannedActivityRecord] = [:]
        for record in try modelContext.fetch(FetchDescriptor<PlannedActivityRecord>()) {
            recordsByID[record.id] = record
        }

        for plan in plans {
            if let existing = recordsByID[plan.id] {
                try existing.update(from: plan)
            } else {
                let record = try PlannedActivityRecord(plan: plan)
                modelContext.insert(record)
                recordsByID[plan.id] = record
            }
        }
        try modelContext.save()
    }

    /// See `PlanStore/plan(id:)`.
    public func plan(id: UUID) async throws -> PlannedActivity? {
        try fetchPlanRecord(id: id)?.toPlan()
    }

    /// See `PlanStore/deletePlan(id:)`.
    public func deletePlan(id: UUID) async throws {
        guard let record = try fetchPlanRecord(id: id) else { return }
        modelContext.delete(record)
        try modelContext.save()
    }

    private func fetchPlanRecord(id: UUID) throws -> PlannedActivityRecord? {
        let descriptor = FetchDescriptor<PlannedActivityRecord>(predicate: #Predicate { $0.id == id })
        return try modelContext.fetch(descriptor).first
    }

    // MARK: WorkoutLibraryStore

    /// See `WorkoutLibraryStore/workouts()`.
    public func workouts() async throws -> [StructuredWorkout] {
        try modelContext.fetch(FetchDescriptor<StructuredWorkoutRecord>()).compactMap { record in
            do {
                return try record.toWorkout()
            } catch {
                Logging.persistence.error(
                    "Skipping workout \(record.id, privacy: .public) that can't be decoded: \(String(describing: error), privacy: .public)"
                )
                return nil
            }
        }
    }

    /// See `WorkoutLibraryStore/workout(id:)`.
    public func workout(id: UUID) async throws -> StructuredWorkout? {
        try fetchWorkoutRecord(id: id)?.toWorkout()
    }

    /// See `WorkoutLibraryStore/upsert(_:)`. See ``upsert(_:)`` (`ActivityStore`'s) for why this
    /// looks up every existing record with one fetch rather than one fetch per incoming workout,
    /// and why newly inserted records are added back into that lookup as they're created.
    public func upsert(_ workouts: [StructuredWorkout]) async throws {
        var recordsByID: [UUID: StructuredWorkoutRecord] = [:]
        for record in try modelContext.fetch(FetchDescriptor<StructuredWorkoutRecord>()) {
            recordsByID[record.id] = record
        }

        for workout in workouts {
            if let existing = recordsByID[workout.id] {
                try existing.update(from: workout)
            } else {
                let record = try StructuredWorkoutRecord(workout: workout)
                modelContext.insert(record)
                recordsByID[workout.id] = record
            }
        }
        try modelContext.save()
    }

    /// See `WorkoutLibraryStore/deleteWorkout(id:)`.
    public func deleteWorkout(id: UUID) async throws {
        guard let record = try fetchWorkoutRecord(id: id) else { return }
        modelContext.delete(record)
        try modelContext.save()
    }

    private func fetchWorkoutRecord(id: UUID) throws -> StructuredWorkoutRecord? {
        let descriptor = FetchDescriptor<StructuredWorkoutRecord>(predicate: #Predicate { $0.id == id })
        return try modelContext.fetch(descriptor).first
    }

    // MARK: CycleStore

    /// See `CycleStore/cycles(in:)`.
    public func cycles(in range: ClosedRange<Date>) async throws -> [TrainingCycle] {
        try modelContext.fetch(FetchDescriptor<TrainingCycleRecord>())
            .map { try $0.toCycle() }
            .filter { $0.dateRange.overlaps(range) }
    }

    /// See `CycleStore/cycle(id:)`.
    public func cycle(id: UUID) async throws -> TrainingCycle? {
        try fetchCycleRecord(id: id)?.toCycle()
    }

    /// See `CycleStore/upsert(_:)`. Nesting/overlap validation is shared with every other
    /// `CycleStore` conformer via `CycleNestingValidator`. Reuses the one fetch this needs anyway
    /// (to decode every existing cycle for validation) as the update lookup too, rather than
    /// fetching again per cycle — see ``upsert(_:)`` (`ActivityStore`'s) for why that matters, and
    /// why newly inserted records are added back into that lookup as they're created.
    public func upsert(_ cycles: [TrainingCycle]) async throws {
        var existingRecordsByID: [UUID: TrainingCycleRecord] = [:]
        var existingByID: [UUID: TrainingCycle] = [:]
        for record in try modelContext.fetch(FetchDescriptor<TrainingCycleRecord>()) {
            existingRecordsByID[record.id] = record
            existingByID[record.id] = try record.toCycle()
        }
        try CycleNestingValidator.validate(cycles, existing: existingByID)

        for cycle in cycles {
            if let existing = existingRecordsByID[cycle.id] {
                try existing.update(from: cycle)
            } else {
                let record = try TrainingCycleRecord(cycle: cycle)
                modelContext.insert(record)
                existingRecordsByID[cycle.id] = record
            }
        }
        try modelContext.save()
    }

    /// See `CycleStore/deleteCycle(id:)`.
    public func deleteCycle(id: UUID) async throws {
        let hasChildren = try modelContext.fetch(FetchDescriptor<TrainingCycleRecord>())
            .contains { try $0.toCycle().parentID == id }
        guard !hasChildren else {
            throw CycleStoreError.hasChildren(id)
        }
        guard let record = try fetchCycleRecord(id: id) else { return }
        modelContext.delete(record)
        try modelContext.save()
    }

    private func fetchCycleRecord(id: UUID) throws -> TrainingCycleRecord? {
        let descriptor = FetchDescriptor<TrainingCycleRecord>(predicate: #Predicate { $0.id == id })
        return try modelContext.fetch(descriptor).first
    }

    // MARK: RaceStore

    /// See `RaceStore/races(in:)`.
    ///
    /// A record that can't be decoded, such as a race stored before races had a distance, is skipped
    /// and logged rather than thrown (MVP5-138), as for goals. It stays in the store untouched.
    public func races(in range: ClosedRange<Date>) async throws -> [Race] {
        try modelContext.fetch(FetchDescriptor<RaceRecord>()).compactMap { record in
            do {
                return try record.toRace()
            } catch {
                Logging.persistence.error(
                    "Skipping race \(record.id, privacy: .public) that can't be decoded: \(String(describing: error), privacy: .public)"
                )
                return nil
            }
        }
        .filter { range.contains($0.date) }
    }

    /// See `RaceStore/race(id:)`.
    public func race(id: UUID) async throws -> Race? {
        try fetchRaceRecord(id: id)?.toRace()
    }

    /// See `RaceStore/upsert(_:)`.
    public func upsert(_ races: [Race]) async throws {
        try races.forEach { try $0.validate() }
        var existingRecordsByID: [UUID: RaceRecord] = [:]
        for record in try modelContext.fetch(FetchDescriptor<RaceRecord>()) {
            existingRecordsByID[record.id] = record
        }
        for race in races {
            if let existing = existingRecordsByID[race.id] {
                try existing.update(from: race)
            } else {
                modelContext.insert(try RaceRecord(race: race))
            }
        }
        try modelContext.save()
    }

    /// See `RaceStore/deleteRace(id:)`.
    public func deleteRace(id: UUID) async throws {
        guard let record = try fetchRaceRecord(id: id) else { return }
        modelContext.delete(record)
        try modelContext.save()
    }

    private func fetchRaceRecord(id: UUID) throws -> RaceRecord? {
        let descriptor = FetchDescriptor<RaceRecord>(predicate: #Predicate { $0.id == id })
        return try modelContext.fetch(descriptor).first
    }

    // MARK: GoalStore

    /// See `GoalStore/goals()`.
    ///
    /// A record that can't be decoded is skipped and logged rather than thrown (MVP2-139): goals sync,
    /// so another device running a newer version can write a target kind this one doesn't know, and
    /// one such goal mustn't make `TrainingModel.load(in:asOf:)` fail for everything else. It stays
    /// in the store untouched.
    public func goals() async throws -> [Goal] {
        try modelContext.fetch(FetchDescriptor<GoalRecord>()).compactMap { record in
            do {
                return try record.toGoal()
            } catch {
                Logging.persistence.error(
                    "Skipping goal \(record.id, privacy: .public) that can't be decoded: \(String(describing: error), privacy: .public)"
                )
                return nil
            }
        }
    }

    /// See `GoalStore/goal(id:)`.
    public func goal(id: UUID) async throws -> Goal? {
        try fetchGoalRecord(id: id)?.toGoal()
    }

    /// See `GoalStore/upsert(_:)`.
    public func upsert(_ goals: [Goal]) async throws {
        var existingRecordsByID: [UUID: GoalRecord] = [:]
        for record in try modelContext.fetch(FetchDescriptor<GoalRecord>()) {
            existingRecordsByID[record.id] = record
        }
        for goal in goals {
            if let existing = existingRecordsByID[goal.id] {
                try existing.update(from: goal)
            } else {
                modelContext.insert(try GoalRecord(goal: goal))
            }
        }
        try modelContext.save()
    }

    /// See `GoalStore/deleteGoal(id:)`.
    public func deleteGoal(id: UUID) async throws {
        guard let record = try fetchGoalRecord(id: id) else { return }
        modelContext.delete(record)
        try modelContext.save()
    }

    private func fetchGoalRecord(id: UUID) throws -> GoalRecord? {
        let descriptor = FetchDescriptor<GoalRecord>(predicate: #Predicate { $0.id == id })
        return try modelContext.fetch(descriptor).first
    }

    // MARK: TrainingPlanStore

    /// See `TrainingPlanStore/trainingPlans()`.
    ///
    /// A record that can't be decoded is skipped and logged rather than thrown, as for goals: plans
    /// sync, so another device on a newer version can write a status this one doesn't know, and one
    /// such plan mustn't make `TrainingModel.load(in:asOf:)` fail for everything else.
    public func trainingPlans() async throws -> [TrainingPlan] {
        try modelContext.fetch(FetchDescriptor<TrainingPlanRecord>()).compactMap { record in
            do {
                return try record.toTrainingPlan()
            } catch {
                Logging.persistence.error(
                    "Skipping training plan \(record.id, privacy: .public) that can't be decoded: \(String(describing: error), privacy: .public)"
                )
                return nil
            }
        }
    }

    /// See `TrainingPlanStore/trainingPlan(id:)`.
    public func trainingPlan(id: UUID) async throws -> TrainingPlan? {
        try fetchTrainingPlanRecord(id: id)?.toTrainingPlan()
    }

    /// See `TrainingPlanStore/upsertTrainingPlan(_:cancelingActivePlanOn:)`. The demotion of the
    /// previously active plan and the write of `plan` go out in one save.
    public func upsertTrainingPlan(_ plan: TrainingPlan, cancelingActivePlanOn date: Date?) async throws {
        var existing: TrainingPlanRecord?
        for record in try modelContext.fetch(FetchDescriptor<TrainingPlanRecord>()) {
            if record.id == plan.id {
                existing = record
            } else if plan.status == .active, var other = try? record.toTrainingPlan(), other.status == .active {
                other.status = date == nil ? .draft : .cancelled
                other.cancelledDate = date
                try record.update(from: other)
            }
        }
        if let existing {
            try existing.update(from: plan)
        } else {
            modelContext.insert(try TrainingPlanRecord(plan: plan))
        }
        try modelContext.save()
    }

    /// See `TrainingPlanStore/adoptUnassigned(intoActivePlanOrNew:)`. One fetch-and-save, so a link
    /// written meanwhile isn't overwritten with a stale copy.
    public func adoptUnassigned(intoActivePlanOrNew newPlan: TrainingPlan) async throws -> Bool {
        let planRecords = try modelContext.fetch(FetchDescriptor<PlannedActivityRecord>())
        let cycleRecords = try modelContext.fetch(FetchDescriptor<TrainingCycleRecord>())
        var orphanPlans: [(PlannedActivityRecord, PlannedActivity)] = []
        for record in planRecords {
            let plan = try record.toPlan()
            if plan.planID == nil { orphanPlans.append((record, plan)) }
        }
        var orphanCycles: [(TrainingCycleRecord, TrainingCycle)] = []
        for record in cycleRecords {
            let cycle = try record.toCycle()
            if cycle.planID == nil { orphanCycles.append((record, cycle)) }
        }
        guard !orphanPlans.isEmpty || !orphanCycles.isEmpty else { return false }

        let existing = try await trainingPlans().canonicalActivePlan
        let targetID: UUID
        if let existing {
            targetID = existing.id
        } else {
            targetID = newPlan.id
            if let record = try fetchTrainingPlanRecord(id: newPlan.id) {
                try record.update(from: newPlan)
            } else {
                modelContext.insert(try TrainingPlanRecord(plan: newPlan))
            }
        }
        for (record, var plan) in orphanPlans {
            plan.planID = targetID
            try record.update(from: plan)
        }
        for (record, var cycle) in orphanCycles {
            cycle.planID = targetID
            try record.update(from: cycle)
        }
        try modelContext.save()
        return true
    }

    /// See `TrainingPlanStore/insertTrainingPlan(_:cycles:plannedActivities:)`. Everything goes out in
    /// one save, after the cycles are validated.
    public func insertTrainingPlan(_ plan: TrainingPlan, cycles: [TrainingCycle], plannedActivities: [PlannedActivity]) async throws {
        var existingCycles: [UUID: TrainingCycle] = [:]
        for record in try modelContext.fetch(FetchDescriptor<TrainingCycleRecord>()) {
            existingCycles[record.id] = try record.toCycle()
        }
        try CycleNestingValidator.validate(cycles, existing: existingCycles)

        for record in try modelContext.fetch(FetchDescriptor<TrainingPlanRecord>()) where plan.status == .active {
            if var other = try? record.toTrainingPlan(), other.status == .active, other.id != plan.id {
                other.status = .draft
                try record.update(from: other)
            }
        }
        modelContext.insert(try TrainingPlanRecord(plan: plan))
        for cycle in cycles { modelContext.insert(try TrainingCycleRecord(cycle: cycle)) }
        for planned in plannedActivities { modelContext.insert(try PlannedActivityRecord(plan: planned)) }
        try modelContext.save()
    }

    /// See `TrainingPlanStore/deleteTrainingPlan(id:)`. Refuses, before changing anything, a plan with a
    /// completed workout; otherwise the plan, its cycles and its planned workouts go in one save.
    public func deleteTrainingPlan(id: UUID) async throws {
        guard let record = try fetchTrainingPlanRecord(id: id) else { return }
        let ownedWorkouts = try modelContext.fetch(FetchDescriptor<PlannedActivityRecord>())
            .filter { try $0.toPlan().planID == id }
        guard try !ownedWorkouts.contains(where: { try $0.toPlan().completedActivityID != nil }) else {
            throw TrainingPlanError.hasCompletedWorkouts(id)
        }
        for cycleRecord in try modelContext.fetch(FetchDescriptor<TrainingCycleRecord>()) {
            if try cycleRecord.toCycle().planID == id { modelContext.delete(cycleRecord) }
        }
        for planRecord in ownedWorkouts { modelContext.delete(planRecord) }
        modelContext.delete(record)
        try modelContext.save()
    }

    private func fetchTrainingPlanRecord(id: UUID) throws -> TrainingPlanRecord? {
        let descriptor = FetchDescriptor<TrainingPlanRecord>(predicate: #Predicate { $0.id == id })
        return try modelContext.fetch(descriptor).first
    }

    // MARK: WorkoutTemplateStore

    /// See `WorkoutTemplateStore/templates()`.
    ///
    /// A record that can't be decoded is skipped and logged rather than thrown, as for goals: templates
    /// sync, so another device on a newer version can write a step kind or goal this one doesn't know,
    /// and one such template mustn't make `TrainingModel.load(in:asOf:)` fail for everything else. It
    /// stays in the store untouched.
    public func templates() async throws -> [WorkoutTemplate] {
        try modelContext.fetch(FetchDescriptor<WorkoutTemplateRecord>()).compactMap { record in
            do {
                return try record.toTemplate()
            } catch {
                Logging.persistence.error(
                    "Skipping template \(record.id, privacy: .public) that can't be decoded: \(String(describing: error), privacy: .public)"
                )
                return nil
            }
        }
    }

    /// See `WorkoutTemplateStore/template(id:)`.
    ///
    /// Returns `nil` and logs for a record that can't be decoded, as ``templates()`` skips it, so the
    /// two never disagree about whether a template exists.
    public func template(id: UUID) async throws -> WorkoutTemplate? {
        guard let record = try fetchTemplateRecord(id: id) else { return nil }
        do {
            return try record.toTemplate()
        } catch {
            Logging.persistence.error(
                "Template \(id, privacy: .public) can't be decoded: \(String(describing: error), privacy: .public)"
            )
            return nil
        }
    }

    /// See `WorkoutTemplateStore/upsert(_:)`.
    public func upsert(_ templates: [WorkoutTemplate]) async throws {
        var existingRecordsByID: [UUID: WorkoutTemplateRecord] = [:]
        for record in try modelContext.fetch(FetchDescriptor<WorkoutTemplateRecord>()) {
            existingRecordsByID[record.id] = record
        }
        for template in templates {
            if let existing = existingRecordsByID[template.id] {
                try existing.update(from: template)
            } else {
                modelContext.insert(try WorkoutTemplateRecord(template: template))
            }
        }
        try modelContext.save()
    }

    /// See `WorkoutTemplateStore/deleteTemplate(id:)`.
    public func deleteTemplate(id: UUID) async throws {
        guard let record = try fetchTemplateRecord(id: id) else { return }
        modelContext.delete(record)
        try modelContext.save()
    }

    private func fetchTemplateRecord(id: UUID) throws -> WorkoutTemplateRecord? {
        let descriptor = FetchDescriptor<WorkoutTemplateRecord>(predicate: #Predicate { $0.id == id })
        return try modelContext.fetch(descriptor).first
    }

    // MARK: ShoeStore

    /// See `ShoeStore/shoes()`. A record that can't be decoded is skipped and logged, as for templates.
    public func shoes() async throws -> [Shoe] {
        try modelContext.fetch(FetchDescriptor<WorkoutWearRecord>()).compactMap { record in
            do {
                return try record.toShoe()
            } catch {
                Logging.persistence.error(
                    "Skipping shoe \(record.id, privacy: .public) that can't be decoded: \(String(describing: error), privacy: .public)"
                )
                return nil
            }
        }
    }

    /// See `ShoeStore/upsert(_:)`.
    public func upsert(_ shoes: [Shoe]) async throws {
        var existingRecordsByID: [UUID: WorkoutWearRecord] = [:]
        for record in try modelContext.fetch(FetchDescriptor<WorkoutWearRecord>()) {
            existingRecordsByID[record.id] = record
        }
        for shoe in shoes {
            if let existing = existingRecordsByID[shoe.id] {
                try existing.update(from: shoe)
            } else {
                modelContext.insert(try WorkoutWearRecord(shoe: shoe))
            }
        }
        try modelContext.save()
    }

    /// See `ShoeStore/deleteShoe(id:)`.
    public func deleteShoe(id: UUID) async throws {
        let descriptor = FetchDescriptor<WorkoutWearRecord>(predicate: #Predicate { $0.id == id })
        guard let record = try modelContext.fetch(descriptor).first else { return }
        modelContext.delete(record)
        try modelContext.save()
    }

    // MARK: AthleteStore

    /// See `AthleteStore/athleteProfile()`.
    ///
    /// The profile is kept in two places (MVP2-131): the whole of it in the local-only
    /// ``AthleteProfileRecord``, and just the athlete's own preferences in the CloudKit-synced
    /// ``AthletePreferencesRecord``. When the synced record exists its preferences replace the local
    /// ones, so a change made on another device shows up here; the health-derived fields (sex, date of
    /// birth, heart-rate settings) and the height only ever come from the local record.
    public func athleteProfile() async throws -> AthleteProfile? {
        guard let local = try singletonRecordIfExists()?.toProfile() else { return nil }
        guard let preferences = try preferencesRecordIfExists()?.toPreferences() else { return local }
        return preferences.apply(to: local)
    }

    /// See `AthleteStore/save(_:)`. Writes the whole profile locally and its preferences to the
    /// synced record, in one save.
    public func save(_ profile: AthleteProfile) async throws {
        let record = try singletonRecord()
        try record.update(from: profile)
        let preferences = AthletePreferences(of: profile)
        if let existing = try preferencesRecordIfExists() {
            try existing.update(from: preferences)
        } else {
            modelContext.insert(try AthletePreferencesRecord(preferences: preferences))
        }
        try modelContext.save()
    }

    /// See `AthleteStore/importAnchor()`.
    public func importAnchor() async throws -> ImportAnchor? {
        guard let data = try singletonRecordIfExists()?.importAnchorData else { return nil }
        return ImportAnchor(data: data)
    }

    /// See `AthleteStore/saveImportAnchor(_:)`.
    public func saveImportAnchor(_ anchor: ImportAnchor?) async throws {
        let record = try singletonRecord()
        record.importAnchorData = anchor?.data
        try modelContext.save()
    }

    private func preferencesRecordIfExists() throws -> AthletePreferencesRecord? {
        try modelContext.fetch(FetchDescriptor<AthletePreferencesRecord>()).first
    }

    private func singletonRecordIfExists() throws -> AthleteProfileRecord? {
        try modelContext.fetch(FetchDescriptor<AthleteProfileRecord>()).first
    }

    /// Fetches the one ``AthleteProfileRecord``, creating (but not yet saving) it if this is the
    /// first write of either the profile or the import anchor.
    private func singletonRecord() throws -> AthleteProfileRecord {
        if let existing = try singletonRecordIfExists() {
            return existing
        }
        let record = AthleteProfileRecord()
        modelContext.insert(record)
        return record
    }

    // MARK: FitnessMetricsCacheStore
    //
    // Unlike most other `in:`-range queries in this file, these push their date bound into the
    // fetch predicate/sort rather than fetching every row and filtering in Swift — `day` (unlike
    // most other records' date fields) is a plain queryable column, not something buried inside an
    // opaque `Data` payload, so there's no reason not to, and the cache is exactly the table most
    // likely to accumulate years of one-row-per-day history.

    /// See `FitnessMetricsCacheStore/cachedMetrics(in:)`.
    public func cachedMetrics(in range: ClosedRange<Date>) async throws -> [FitnessMetrics] {
        let lowerBound = range.lowerBound
        let upperBound = range.upperBound
        let descriptor = FetchDescriptor<FitnessMetricsRecord>(
            predicate: #Predicate { $0.day >= lowerBound && $0.day <= upperBound }
        )
        return try modelContext.fetch(descriptor).map { try $0.toMetrics() }
    }

    /// See `FitnessMetricsCacheStore/cachedMetrics(immediatelyBefore:)`.
    public func cachedMetrics(immediatelyBefore date: Date) async throws -> FitnessMetrics? {
        var descriptor = FetchDescriptor<FitnessMetricsRecord>(predicate: #Predicate { $0.day < date })
        descriptor.sortBy = [SortDescriptor(\.day, order: .reverse)]
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first.map { try $0.toMetrics() }
    }

    /// See `FitnessMetricsCacheStore/recentLoads(before:count:)`. Reads the queryable `load`
    /// column directly rather than `toMetrics()`, so this never decodes a payload just for one
    /// `Double`.
    public func recentLoads(before date: Date, count: Int) async throws -> [Double] {
        var descriptor = FetchDescriptor<FitnessMetricsRecord>(predicate: #Predicate { $0.day < date })
        descriptor.sortBy = [SortDescriptor(\.day, order: .reverse)]
        descriptor.fetchLimit = count
        // Fetched newest-first (to get the *trailing* `count` via `fetchLimit`) — reversed back to
        // the oldest-first order the protocol documents.
        return try modelContext.fetch(descriptor).map(\.load).reversed()
    }

    /// See `FitnessMetricsCacheStore/latestCachedDay()`.
    public func latestCachedDay() async throws -> Date? {
        var descriptor = FetchDescriptor<FitnessMetricsRecord>()
        descriptor.sortBy = [SortDescriptor(\.day, order: .reverse)]
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first?.day
    }

    /// See `FitnessMetricsCacheStore/earliestCachedDay()`.
    public func earliestCachedDay() async throws -> Date? {
        var descriptor = FetchDescriptor<FitnessMetricsRecord>()
        descriptor.sortBy = [SortDescriptor(\.day)]
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first?.day
    }

    /// See `FitnessMetricsCacheStore/upsert(_:)`. See ``upsert(_:)`` (`ActivityStore`'s) for why
    /// this looks up every existing record with one fetch rather than one fetch per incoming day,
    /// and why newly inserted records are added back into that lookup as they're created.
    public func upsert(_ metrics: [FitnessMetrics]) async throws {
        var recordsByDay: [Date: FitnessMetricsRecord] = [:]
        for record in try modelContext.fetch(FetchDescriptor<FitnessMetricsRecord>()) {
            recordsByDay[record.day] = record
        }

        for metric in metrics {
            if let existing = recordsByDay[metric.day] {
                try existing.update(from: metric)
            } else {
                let record = try FitnessMetricsRecord(metrics: metric)
                modelContext.insert(record)
                recordsByDay[metric.day] = record
            }
        }
        try modelContext.save()
    }

    /// See `FitnessMetricsCacheStore/deleteCachedMetrics(from:)`.
    ///
    /// Not currently called by ``TrainingModel``'s own cache-fill algorithm — every previously
    /// cached day within a recompute's range gets overwritten via ``upsert(_:)`` rather than
    /// needing an explicit delete-then-reinsert, since a recompute always extends at least through
    /// whatever was last cached. Kept as public store API surface (tested at this layer) for a
    /// future explicit "clear the cache" action or a full-resync path that wants to start clean.
    public func deleteCachedMetrics(from date: Date) async throws {
        let descriptor = FetchDescriptor<FitnessMetricsRecord>(predicate: #Predicate { $0.day >= date })
        let records = try modelContext.fetch(descriptor)
        for record in records {
            modelContext.delete(record)
        }
        try modelContext.save()
    }

    /// See `FitnessMetricsCacheStore/dirtyWatermark()`.
    public func dirtyWatermark() async throws -> Date? {
        try cacheStateSingletonRecordIfExists()?.dirtyWatermark
    }

    /// See `FitnessMetricsCacheStore/markDirty(from:)`.
    public func markDirty(from date: Date) async throws {
        let record = try cacheStateSingletonRecord()
        record.dirtyWatermark = min(record.dirtyWatermark ?? .distantFuture, date)
        try modelContext.save()
    }

    /// See `FitnessMetricsCacheStore/clearDirtyWatermark()`.
    public func clearDirtyWatermark() async throws {
        guard let record = try cacheStateSingletonRecordIfExists() else { return }
        record.dirtyWatermark = nil
        try modelContext.save()
    }

    private func cacheStateSingletonRecordIfExists() throws -> FitnessMetricsCacheStateRecord? {
        try modelContext.fetch(FetchDescriptor<FitnessMetricsCacheStateRecord>()).first
    }

    /// Fetches the one ``FitnessMetricsCacheStateRecord``, creating (but not yet saving) it if this
    /// is the first time the watermark is written.
    private func cacheStateSingletonRecord() throws -> FitnessMetricsCacheStateRecord {
        if let existing = try cacheStateSingletonRecordIfExists() {
            return existing
        }
        let record = FitnessMetricsCacheStateRecord()
        modelContext.insert(record)
        return record
    }
}
