import Foundation

/// `importActivities(from:)`, split into its own file per the design's note that
/// `TrainingHealthKit`-dependent facade methods would arrive as additive extensions.
extension TrainingModel {
    /// Runs an incremental import via `importer`, persists the results, and recomputes.
    ///
    /// Reads the previously persisted anchor from ``AthleteStore/importAnchor()``, passes it to
    /// `importer.importActivities(since:)`, then upserts/deletes what came back and saves the new
    /// anchor — the same anchor-cursor round trip every ``ActivityImporting`` conformer expects,
    /// so callers (e.g. the app on pull-to-refresh) never touch `ImportAnchor` themselves.
    ///
    /// - Parameters:
    ///   - importer: The external source to import from, e.g. `HealthKitActivityImporter`.
    ///   - today: Passed through to ``recompute(asOf:)``.
    /// - Throws: Whatever `importer` or the stores throw. Errors surface after whatever already
    ///   completed (e.g. the upsert) has been persisted — only the anchor save and reload are
    ///   skipped, so a failed anchor save simply makes the next import re-fetch what this one
    ///   already wrote, which `upsert`'s id-matched replace makes harmless.
    ///
    /// Also reloads ``plans`` alongside ``activities`` (best-effort — a failure refreshing plans
    /// doesn't fail the import) so a newly imported activity auto-matched to a plan by this run
    /// shows as completed on the plan side immediately, not just in the store.
    ///
    /// Serialized against any other in-flight ``importActivities(from:asOf:)``/
    /// ``resyncActivities(from:asOf:)`` call via ``pendingImport``: this run waits for whatever's
    /// already queued to finish before doing its own anchor-read-then-upsert. Without this, two
    /// overlapping calls (e.g. HealthKit background delivery firing during a manual pull-to-refresh,
    /// or a resync racing a normal import) can both read the same stale anchor, both ask the
    /// importer for activities the store doesn't have yet, and both end up inserting the same
    /// HealthKit workout under a different `Activity.id` — `ActivityStore.upsert` matches by id, not
    /// source, so neither insert looks like a duplicate to it. Queueing closes that window by making
    /// sure only one call is ever between the anchor read and the anchor save at a time.
    public func importActivities(from importer: any ActivityImporting, asOf today: Date = .now) async throws {
        try await runQueued { try await self.performImport(from: importer, asOf: today) }
    }

    /// Clears the persisted import anchor, then runs ``importActivities(from:asOf:)``.
    ///
    /// A cleared anchor makes `importer.importActivities(since:)` treat the run as a full import —
    /// e.g. `HealthKitActivityImporter` passes `nil` to `HKAnchoredObjectQueryDescriptor`, which
    /// redelivers every matching HealthKit sample rather than only what changed since some prior
    /// point. `ActivityStore.upsert(_:)` still matches by id, so re-delivered activities replace
    /// their existing records in place rather than duplicating them.
    ///
    /// Use this to pick up a mapping change (e.g. a `Sport` case that used to fall back to
    /// `.other`) for activities that were already imported before the fix, since `Sport` is
    /// resolved once at import time and persisted, not recomputed on every read.
    ///
    /// - Parameters:
    ///   - importer: The external source to import from, e.g. `HealthKitActivityImporter`.
    ///   - today: Passed through to ``recompute(asOf:)``.
    /// - Throws: Whatever `importActivities(from:asOf:)` throws, or whatever
    ///   ``AthleteStore/saveImportAnchor(_:)`` throws clearing the anchor beforehand. In either
    ///   case the anchor stays cleared — the next import (resync or otherwise) will also be a full
    ///   one, which `upsert`'s id-matched replace makes harmless, same as a failed anchor save in
    ///   ``importActivities(from:asOf:)`` itself.
    ///
    /// The anchor clear is queued behind any in-flight import too (not run immediately), for the
    /// same reason ``importActivities(from:asOf:)`` queues: an import already in flight would
    /// otherwise save its own (pre-resync) anchor right after this clears it, silently undoing the
    /// resync and leaving the next run incremental instead of full.
    public func resyncActivities(from importer: any ActivityImporting, asOf today: Date = .now) async throws {
        try await runQueued {
            try await self.stores.athleteStore.saveImportAnchor(nil)
            try await self.performImport(from: importer, asOf: today)
        }
    }

    /// Runs `operation` after waiting for whatever's already in ``pendingImport``, and leaves this
    /// call as the new ``pendingImport`` for the next one to wait on. `previous`'s error (if any) is
    /// swallowed, not rethrown — a prior import failing shouldn't prevent this one from running.
    ///
    /// Not `private`: also used by ``TrainingModel/deduplicateActivities(asOf:)`` (a plain store
    /// operation with no `ActivityImporting` dependency, hence its own file) to serialize against
    /// imports the same way two imports serialize against each other.
    ///
    /// Never call a queued public method (``importActivities(from:asOf:)``,
    /// ``updateAthlete(asOf:_:)``, ``linkActivity(id:toPlan:asOf:)`` and the like) from inside
    /// `operation`: it would wait for `operation` itself to finish, which never happens.
    func runQueued(_ operation: @escaping () async throws -> Void) async throws {
        let previous = pendingImport
        let task = Task {
            _ = try? await previous?.value
            try await operation()
        }
        pendingImport = task
        try await task.value
    }

    private func performImport(from importer: any ActivityImporting, asOf today: Date) async throws {
        let anchor = try await stores.athleteStore.importAnchor()
        let result = try await importer.importActivities(since: anchor)
        try await applyImport(result, savingAnchor: true, asOf: today)
    }

    /// Persists `result` and brings the model up to date: the part of an import after the importer has
    /// run. Also how a calendar file's completed activities are added (MVP2-107), with
    /// `savingAnchor` off, so the file doesn't move HealthKit's cursor.
    ///
    /// A new activity that is the same workout as a placeholder made from a calendar file (see
    /// `PlaceholderActivityMatching`) replaces it: the placeholder is removed without a tombstone,
    /// its plan is released, and the plan is matched again to the real workout.
    ///
    /// Call from inside ``runQueued(_:)``, like ``performImport(from:asOf:)``.
    func applyImport(_ result: ImportResult, savingAnchor: Bool, asOf today: Date) async throws {
        // An import that throws after it has written to the stores never reaches `recompute`, so the
        // kept refined estimator would outlive a change it was built before, and a later import that
        // finds nothing new would keep it. Any early exit therefore forgets it (MVP2-161).
        var finished = false
        defer { if !finished { invalidateRefinedEstimator() } }
        // Captured before deleting: once an activity is gone, the store can no longer answer what
        // day it occupied, and a persisted fitness-metrics cache needs that date to know how far
        // back to invalidate.
        var deletedStarts: [Date] = []
        for source in result.deletedSources {
            if let existing = try await stores.activityStore.activity(source: source) {
                deletedStarts.append(existing.start)
                // Removing a piece dissolves the join it belongs to, which is attributed to the
                // *earliest* piece's day — possibly the day before this piece's, e.g. a session
                // split across midnight — so that day's cached load has to be rebuilt too.
                var removedIDs = [existing.id]
                if let join = try await stores.activityStore.joinedActivity(containing: existing.id) {
                    deletedStarts.append(join.start)
                    removedIDs.append(join.id)
                }
                try await releasePlans(heldBy: removedIDs)
            }
        }

        // A source the athlete already resolved via `deleteActivity(id:)` (MVP1-63/MVP1-64) stays
        // deleted even if `importer` still reports it — without this, every incremental sync (or a
        // full resync) would silently re-insert every duplicate/conflict the athlete had already
        // cleaned up, since the external source has no notion of TrainingKit's own deletes.
        let tombstoned = try await stores.activityStore.tombstonedSources(among: result.upserted.map(\.source))
        let untombstoned = tombstoned.isEmpty ? result.upserted : result.upserted.filter { !tombstoned.contains($0.source) }
        // An importer may have stored a route for an activity it reported (MAC-108); one that isn't
        // kept leaves no route behind.
        if let routeStore = stores.routeStore {
            for dropped in result.upserted where tombstoned.contains(dropped.source) {
                try await routeStore.deleteRoute(activityID: dropped.id)
            }
        }

        // An importer builds each activity fresh, without the athlete's or reconciler's plan link
        // (see ``Activity/linkedPlanID``); carry an existing link over so a re-import of a changed
        // workout doesn't silently drop a match, including a manual one.
        var toUpsert: [Activity] = untombstoned
        var newActivities: [Activity] = []
        let existingByID = try await stores.activityStore.activities(ids: toUpsert.map(\.id))
        // Plan → workout, read once per plan however many linked activities share a re-import.
        var plannedWorkouts: [UUID: StructuredWorkout?] = [:]
        for index in toUpsert.indices {
            if let existing = existingByID[toUpsert[index].id] {
                if toUpsert[index].linkedPlanID == nil { toUpsert[index].linkedPlanID = existing.linkedPlanID }
                // Likewise the hint, in case this run's WorkoutKit lookup failed.
                if toUpsert[index].scheduledPlanID == nil { toUpsert[index].scheduledPlanID = existing.scheduledPlanID }
                // And the streams (MVP2-146): a query that failed this run, or one the athlete has since
                // refused access to, comes back empty, and replacing a recording with nothing would
                // lose the pace chart, the forecasts' data and the heart-rate zones for good.
                // What the athlete entered (IOS-119) survives: no source knows the title, notes or tags.
                toUpsert[index].title = existing.title ?? toUpsert[index].title
                toUpsert[index].notes = existing.notes ?? toUpsert[index].notes
                toUpsert[index].tags = existing.tags ?? toUpsert[index].tags
                toUpsert[index].shoeID = existing.shoeID ?? toUpsert[index].shoeID
                toUpsert[index].mapType = existing.mapType ?? toUpsert[index].mapType
                toUpsert[index].perceivedExertion = existing.perceivedExertion ?? toUpsert[index].perceivedExertion
                // The sport and venue the athlete chose win over the source's.
                if existing.isSportEdited {
                    toUpsert[index].sport = existing.sport
                    toUpsert[index].venue = existing.venue
                    toUpsert[index].isSportEdited = true
                }
                // A re-import brings the source's sport back, so a linked activity takes its plan's again.
                if let planID = toUpsert[index].linkedPlanID, !toUpsert[index].isSportEdited {
                    if plannedWorkouts[planID] == nil { plannedWorkouts[planID] = .some(try await plannedWorkout(planID: planID)) }
                    toUpsert[index] = toUpsert[index].adoptingSportAndVenue(of: plannedWorkouts[planID] ?? nil, athlete: athlete)
                }
                if toUpsert[index].speed.isEmpty { toUpsert[index].speed = existing.speed }
                if toUpsert[index].heartRate.isEmpty { toUpsert[index].heartRate = existing.heartRate }
                // The sensors go with the samples: nothing read keeps what was read before.
                toUpsert[index].heartRateSensors = toUpsert[index].heartRateSensors ?? existing.heartRateSensors
                // As are the series, with their summaries.
                if toUpsert[index].elevationSamples?.isEmpty ?? true, let stored = existing.elevationSamples,
                   !stored.isEmpty || toUpsert[index].elevationSamples == nil {
                    toUpsert[index].elevationSamples = stored
                }
                if toUpsert[index].cadenceSamples?.isEmpty ?? true, let stored = existing.cadenceSamples,
                   !stored.isEmpty || toUpsert[index].cadenceSamples == nil {
                    toUpsert[index].cadenceSamples = stored
                }
                if toUpsert[index].runningDynamics?.isEmpty ?? true, let stored = existing.runningDynamics,
                   !stored.isEmpty || toUpsert[index].runningDynamics == nil {
                    toUpsert[index].runningDynamics = stored
                }
                if toUpsert[index].powerSamples?.isEmpty ?? true, let stored = existing.powerSamples,
                   !stored.isEmpty || toUpsert[index].powerSamples == nil {
                    toUpsert[index].powerSamples = stored
                }
                toUpsert[index].powerSource = toUpsert[index].powerSource ?? existing.powerSource
                toUpsert[index].elevation = toUpsert[index].elevation ?? existing.elevation
                toUpsert[index].cadence = toUpsert[index].cadence ?? existing.cadence
                toUpsert[index].recordedElevation = toUpsert[index].recordedElevation ?? existing.recordedElevation
            } else {
                newActivities.append(toUpsert[index])
            }
        }

        // The placeholders to delete once what replaces them is stored.
        var replaced: [(id: UUID, source: ActivitySource?)] = []

        // Placeholders the real workouts replace. One read for the whole batch, not one per activity:
        // a full resync brings in every workout.
        let real = newActivities.filter { !$0.isCalendarImport }
        if let first = real.map(\.start).min(), let last = real.map(\.start).max() {
            let slack = PlaceholderActivityMatching.startTolerance
            let placeholders = try await stores.activityStore
                .activityListItems(in: first.addingTimeInterval(-slack)...last.addingTimeInterval(slack))
                .filter(\.isCalendarImport)
            var removed: Set<UUID> = []
            for activity in real {
                for placeholder in placeholders where !removed.contains(placeholder.id) && placeholder.id != activity.id
                    && PlaceholderActivityMatching.isSameWorkout(
                        sport: activity.sport, venue: activity.venue, start: activity.start, duration: activity.duration, as: placeholder
                    ) {
                    removed.insert(placeholder.id)
                    deletedStarts.append(placeholder.start)
                    try await releasePlans(heldBy: [placeholder.id])
                    let stored = try await stores.activityStore.activity(id: placeholder.id)
                    // What the athlete entered on the placeholder moves to the real workout.
                    if let stored {
                        for index in toUpsert.indices where toUpsert[index].id == activity.id {
                            toUpsert[index].takeEntries(from: stored)
                        }
                        for index in newActivities.indices where newActivities[index].id == activity.id {
                            newActivities[index].takeEntries(from: stored)
                        }
                    }
                    replaced.append((placeholder.id, stored?.source))
                }
            }
        }

        var refreshedJoinDays: [Date] = []
        if !toUpsert.isEmpty {
            try await stores.activityStore.upsert(toUpsert)
            // Only now: had the upsert failed, what the athlete entered on a placeholder would be gone with it.
            // A placeholder from a HealthKit workout id is removed by source, which leaves no tombstone, so that
            // workout still imports if HealthKit reports it.
            for placeholder in replaced {
                if let source = placeholder.source, source.hasNaturalKey {
                    try await stores.activityStore.deleteActivity(source: source)
                } else {
                    try await stores.activityStore.deleteActivity(id: placeholder.id)
                }
            }
            // A re-imported piece of a joined session changes what that join should show.
            refreshedJoinDays = try await refreshJoins(containing: toUpsert.map(\.id))
        }
        for source in result.deletedSources {
            try await stores.activityStore.deleteActivity(source: source)
        }
        if savingAnchor { try await stores.athleteStore.saveImportAnchor(result.anchor) }

        // Only brand-new activities are auto-matched, so an activity the athlete unlinked stays
        // unlinked when it's re-imported.
        // Best-effort: the import itself has already landed (and its anchor is saved), so a failure
        // matching plans must not skip the cache invalidation and reload below.
        do {
            try await reconcile(newActivities)
        } catch {
            Logging.dataImport.error("Matching imported activities to plans failed: \(error.localizedDescription)")
        }

        // After matching, which can give an activity its plan's venue. Best-effort, as above.
        do {
            try await assignDefaultShoes(to: newActivities.map(\.id))
        } catch {
            Logging.dataImport.error("Assigning default shoes failed: \(error.localizedDescription)")
        }

        let affectedDates = toUpsert.map(\.start) + deletedStarts + refreshedJoinDays
        if let earliest = affectedDates.min() {
            await markCacheDirty(from: earliest)
        }
        // `||=`, not an overwrite: a conformer without incremental-import support is allowed to
        // return a `nil` anchor even on a successful run, and a completed import shouldn't read
        // back as "never imported" just because this particular run didn't produce one.
        hasEverImportedActivities = hasEverImportedActivities || (savingAnchor && result.anchor != nil)

        // A day either side of each activity's own timestamp: a plan the reconciler just matched to
        // it can land up to a day away in absolute time (the reconciler itself widens its own plan
        // fetch the same way, for the athlete-timezone-aware same-day check — see `reconcile(_:)`).
        // Without this margin, a single newly-imported activity collapses the fallback to a
        // zero-width `start...start` instant, and `plans(in:)`'s exact-instant containment check
        // would then almost never match the plan's own `date`, silently leaving `plans` empty.
        let day: TimeInterval = 86_400
        let range = loadedRange ?? Self.union(
            of: toUpsert.map { $0.start.addingTimeInterval(-day)...$0.start.addingTimeInterval(day) },
            fallback: today
        )
        try await reloadActivitiesAndPlans(in: range, bestEffortPlans: true)
        loadedRange = range
        finished = true
        // A pull-to-refresh that finds nothing new changes nothing the refined estimator is built from
        // (MVP2-161), so it keeps the one it has instead of reading every plan and activity again.
        // Edits made to the stores without going through this model (an iCloud sync) are therefore
        // picked up by the estimator at the next change that does, not by an empty refresh.
        // A deleted source counts as a change even when the store no longer has it (`deletedStarts`
        // is empty then): rebuilding is cheap next to keeping a stale estimator.
        let changedAnything = !affectedDates.isEmpty || !result.deletedSources.isEmpty
        await recompute(asOf: today, refinedEstimatorIsCurrent: !changedAnything)
    }

    /// Reloads ``activities`` and ``plans`` from their stores for `range`.
    ///
    /// - Parameter bestEffortPlans: When `true`, a failure reloading `plans` is logged and
    ///   swallowed rather than thrown, for a caller (import) that has already persisted its own
    ///   changes and must not undo them over an unrelated plan-store hiccup. When `false` (a
    ///   manual link/unlink, which hasn't persisted anything the caller can't also just retry), the
    ///   failure propagates as usual.
    func reloadActivitiesAndPlans(in range: ClosedRange<Date>, bestEffortPlans: Bool) async throws {
        activities = try await stores.activityStore.activities(in: range)
        if bestEffortPlans {
            do {
                plans = try await stores.activePlannedActivities(in: range)
            } catch {
                Logging.dataImport.error("Refreshing plans failed: \(error.localizedDescription)")
            }
        } else {
            plans = try await stores.activePlannedActivities(in: range)
        }
    }
}

private extension Activity {
    /// Takes what the athlete entered on `other`: its title, notes, tags, shoes, map type and exertion where this activity has none
    /// of its own, and the sport and venue they chose.
    mutating func takeEntries(from other: Activity) {
        perceivedExertion = perceivedExertion ?? other.perceivedExertion
        if other.isSportEdited {
            sport = other.sport
            venue = other.venue
            isSportEdited = true
        }
        title = title ?? other.title
        notes = notes ?? other.notes
        tags = tags ?? other.tags
        shoeID = shoeID ?? other.shoeID
        mapType = mapType ?? other.mapType
    }
}
