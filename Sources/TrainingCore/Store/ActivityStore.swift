import Foundation

/// Storage contract for completed activities.
public protocol ActivityStore: Sendable {
    /// All activities whose `start` falls within `range`, with any activity that has been joined
    /// into another (see ``saveJoin(_:components:replacing:)``) hidden and the joined activity
    /// shown in its place — so callers (fitness recompute, overlap checks, the UI) see one
    /// activity for a joined session without having to know it was ever split.
    ///
    /// A joined activity is included when *any* of its components starts in `range`, even if its
    /// own `start` (the earliest component's) falls before it, so a range boundary never shows one
    /// piece on its own. Lookups by id/source (``activity(id:)``, ``activity(source:)``) still
    /// find hidden components.
    func activities(in range: ClosedRange<Date>) async throws -> [Activity]

    /// The same activities as ``activities(in:)`` (joins hiding their pieces the same way), as
    /// ``ActivityListItem``s: no samples, so a list over years of history doesn't have to build
    /// them. The order is unspecified.
    ///
    /// The default implementation summarizes ``activities(in:)``; a store that can skip the
    /// samples when reading overrides it.
    ///
    /// - Parameter range: The closed range of start dates to read, with the same join semantics as
    ///   ``activities(in:)``.
    /// - Returns: One item per activity shown, in no particular order.
    /// - Throws: If any stored activity can't be read; no partial result is returned.
    func activityListItems(in range: ClosedRange<Date>) async throws -> [ActivityListItem]

    /// When the newest stored activity started (KIT-25), a joined session's pieces included.
    ///
    /// The default implementation reads ``activityListItems(in:)``; a store that can ask for the newest record overrides it.
    ///
    /// - Returns: The newest start, or `nil` when nothing is stored.
    /// - Throws: If the store can't be read.
    func latestActivityStart() async throws -> Date?

    /// The activities ``activities(in:)`` shows for `range`, each carrying only what the threshold power estimates read
    /// (IOS-187): its id, source, sport, start, duration, ``Activity/powerSource`` and ``Activity/powerEfforts``. The
    /// samples are left empty.
    ///
    /// The default implementation filters ``activities(in:)``; a store that can skip the samples when reading overrides
    /// it, since the estimates run after every import over about 100 days of activities.
    ///
    /// - Parameter range: The closed range of start dates to read, with the same join semantics as
    ///   ``activities(in:)``.
    /// - Returns: The activities that have power efforts, in no particular order.
    /// - Throws: If any stored activity can't be read; no partial result is returned.
    func powerEffortActivities(in range: ClosedRange<Date>) async throws -> [Activity]

    /// The activities ``activities(in:)`` shows for `range`, each carrying only what the best-effort progress reads
    /// (IOS-189): its id, source, sport, start, duration and ``Activity/bestEfforts``. The samples are left empty.
    ///
    /// The default implementation filters ``activities(in:)``; a store that can skip the samples when reading overrides
    /// it, since the progress graph reads about eight months of activities.
    ///
    /// - Parameter range: The closed range of start dates to read, with the same join semantics as
    ///   ``activities(in:)``.
    /// - Returns: The activities that have best efforts, in no particular order.
    /// - Throws: If any stored activity can't be read; no partial result is returned.
    func bestEffortActivities(in range: ClosedRange<Date>) async throws -> [Activity]

    /// Inserts new activities or replaces existing ones matched by `id`.
    ///
    /// Also matched by `source` (except sources with no natural key of their own — `.manual` and
    /// `.testing`, see ``ActivitySource/hasNaturalKey`` — which are never deduped against other
    /// entries of the same case): an incoming activity whose `source` already
    /// belongs to a *different* existing `id` replaces that record instead of inserting a second
    /// one. This is defense-in-depth, not the primary dedupe path — callers are expected to look up
    /// ``activity(source:)`` and reuse its `id` before calling this, and ``TrainingModel``'s own
    /// import path (see ``ActivityImporting``) does exactly that — but it makes `upsert` itself
    /// safe against a caller that skips that lookup, or a source ending up attached to two ids for
    /// any other reason (e.g. a merge race), rather than silently accumulating duplicate rows.
    ///
    /// What is stored has its ``Activity/bestEfforts`` worked out afresh.
    func upsert(_ activities: [Activity]) async throws

    /// The activity from this exact source, if one has already been imported — the dedupe check
    /// a re-import should perform before inserting.
    func activity(source: ActivitySource) async throws -> Activity?

    /// The activity with this id, if any.
    func activity(id: UUID) async throws -> Activity?

    /// The id, source and start of every stored activity, the pieces hidden by a join included
    /// (MAC-108): what ``RouteCatchUp`` walks to find the activities it can read a route for. Unlike
    /// ``activities(in:)`` nothing else is decoded, so a store holding years of history answers this
    /// without building any samples.
    ///
    /// The default implementation reads every activity through ``activities(in:)`` and
    /// ``components(ofJoinedActivity:)``; a store that can read these columns alone overrides it.
    ///
    /// - Returns: One entry per stored activity, newest ``ActivitySourceEntry/start`` first (ties in
    ///   no particular order).
    /// - Throws: Whatever reading the store throws.
    func activitySources() async throws -> [ActivitySourceEntry]

    /// The activities with these ids (hidden join pieces included, like ``activity(id:)``), keyed by
    /// id; ids that aren't in the store are simply absent. One store round trip where a backing
    /// store can do it — an import checks every upserted activity for an existing record, and doing
    /// that one `await` at a time is needlessly slow on a full resync.
    func activities(ids: [UUID]) async throws -> [UUID: Activity]

    /// Removes the activity from this source, if any — the delete half of an ``ActivityImporting``
    /// run that reports a source as removed at the origin.
    func deleteActivity(source: ActivitySource) async throws

    /// Removes the activity with this id, if any — the resolution action for a specific
    /// ``ActivityOverlapChecker`` pair (MVP1-63), as distinct from ``deleteActivity(source:)``
    /// (which removes whatever's currently on a given source, regardless of id).
    ///
    /// Deleting a joined activity removes its components too (each tombstoned like any other
    /// deleted activity) — "delete this activity" means the whole session — except any component
    /// that another join still uses, which stays. Use
    /// ``unjoinActivity(id:)`` to split it back into its pieces instead.
    func deleteActivity(id: UUID) async throws

    /// The subset of `sources` that were deleted via ``deleteActivity(id:)`` and haven't been
    /// re-added since — a fresh ``upsert(_:)`` for a given source clears its tombstone. This is
    /// the resurrection check ``TrainingModel``'s import path (MVP1-64) runs before persisting
    /// whatever an ``ActivityImporting`` conformer reports, so a resolved duplicate/conflict
    /// doesn't come back under a new id just because the external source still reports it.
    ///
    /// Only sources with a natural key (see ``ActivitySource/hasNaturalKey``) are ever
    /// tombstoned — `.manual`/`.testing` activities are never deduped against each other on
    /// re-import in the first place, so there's nothing here to guard.
    func tombstonedSources(among sources: [ActivitySource]) async throws -> Set<ActivitySource>

    /// Removes duplicate records that share the same `source` with a natural key (see
    /// ``ActivitySource/hasNaturalKey``), keeping exactly one per source.
    ///
    /// A one-time cleanup for duplicates already persisted before `upsert(_:)`'s defense-in-depth
    /// dedup existed — `upsert` only clears a stale duplicate when a *new* activity for that
    /// source arrives, so it never retroactively fixes rows already sitting in the store from
    /// before that logic shipped.
    ///
    /// - Returns: The activities that were removed, sorted by `start`, so a caller can invalidate
    ///   anything keyed on their dates (e.g. a fitness-metrics cache).
    @discardableResult
    func deduplicateActivities() async throws -> [Activity]

    /// Stores `merged` — one activity standing in for a session that was recorded in pieces — and
    /// records that `components` are its pieces, in a single atomic step.
    ///
    /// The components stay in the store untouched (still keyed by their own `source`, so a
    /// re-import keeps updating them in place and never resurrects them as separate activities),
    /// but ``activities(in:)`` hides them from now on. ``unjoinActivity(id:)`` reverses this.
    ///
    /// Storing a join under an existing joined activity's own id (with `replacing` empty) rebuilds it
    /// in place.
    ///
    /// - Throws: ``ActivityJoinError/componentAlreadyJoined(_:)`` if any of `components` already
    ///   belongs to a different join that isn't in `replacedJoinIDs`; nothing is stored then.
    ///
    /// - Parameters:
    ///   - merged: The combined activity to store.
    ///   - components: The ids of the underlying, non-joined activities it was built from.
    ///   - replacedJoinIDs: Ids of existing joined activities that `merged` supersedes (because
    ///     one of them was itself joined further); each one's activity and link is removed. Their
    ///     components must be included in `components`.
    ///
    /// The stored activity has its ``Activity/bestEfforts`` worked out afresh.
    func saveJoin(_ merged: Activity, components: [UUID], replacing replacedJoinIDs: [UUID]) async throws

    /// Works out ``Activity/bestEfforts`` for every stored run that lacks them, joined pieces
    /// included, changing nothing else (no tombstones are cleared and nothing is deduplicated).
    ///
    /// A write through this store works them out itself, so only activities stored before IOS-139
    /// need this. A conformer that doesn't persist activities can keep the default, which does nothing.
    ///
    /// - Returns: How many activities were updated.
    func backfillBestEfforts() async throws -> Int

    /// The HealthKit workouts stored without ``Activity/weather``, joined pieces included, as activity ids
    /// keyed by workout id. A conformer that doesn't persist activities can keep the default, which has none.
    func workoutsWithoutWeather() async throws -> [UUID: UUID]

    /// Sets ``Activity/weather`` on the activities with these ids, changing nothing else. Ids that aren't
    /// stored are ignored. A conformer that doesn't persist activities can keep the default, which does nothing.
    ///
    /// - Returns: How many activities were updated.
    func setWeather(_ weather: [UUID: Weather]) async throws -> Int

    /// The HealthKit workouts with heart rate stored without ``Activity/heartRateSensors``, joined
    /// pieces included, as activity ids keyed by workout id. A conformer that doesn't persist activities can
    /// keep the default, which has none.
    func workoutsWithoutHeartRateSensors() async throws -> [UUID: UUID]

    /// Sets ``Activity/heartRateSensors`` on the activities with these ids, changing nothing else. Ids that
    /// aren't stored are ignored. A conformer that doesn't persist activities can keep the default, which does
    /// nothing.
    ///
    /// - Parameter sensors: The sensors of each activity, keyed by activity id.
    /// - Returns: How many activities were updated.
    /// - Throws: Whatever the underlying storage throws.
    func setHeartRateSensors(_ sensors: [UUID: [HeartRateSensor]]) async throws -> Int

    /// The activities without an elevation or cadence series, joined pieces included. A conformer that
    /// doesn't persist activities can keep the default, which has none.
    func activitiesMissingSeries() async throws -> [MissingSeries]

    /// Applies ``Activity/apply(_:)`` to the activities with these ids, changing nothing else. Ids that
    /// aren't stored are ignored. A conformer that doesn't persist activities can keep the default.
    ///
    /// - Returns: How many activities were updated.
    func setSeries(_ updates: [UUID: SeriesUpdate]) async throws -> Int

    /// The overlap warnings the athlete dismissed (IOS-121). A conformer that doesn't persist activities can keep
    /// the default, which has none.
    func dismissedOverlaps() async throws -> Set<DismissedOverlap>

    /// Remembers a dismissed overlap warning; storing one twice is a no-op. The default throws
    /// ``DismissedOverlap/UnsupportedStore``, so a store that can't keep a dismissal never reports it as saved.
    func dismissOverlap(_ overlap: DismissedOverlap) async throws

    /// The joined activity that `componentID` is a piece of, if any — how an import finds the join a
    /// changed or removed piece belongs to.
    func joinedActivity(containing componentID: UUID) async throws -> Activity?

    /// The component activities `id`'s joined activity was built from, earliest first, or an empty
    /// array if `id` isn't a joined activity.
    func components(ofJoinedActivity id: UUID) async throws -> [Activity]

    /// Undoes a join: removes the joined activity `id` and its link, so its components show up
    /// individually again. A no-op if `id` isn't a joined activity.
    func unjoinActivity(id: UUID) async throws

    /// Every join: the joined activity's id and the ids of its pieces, without reading any activity. A conformer that
    /// doesn't persist joins can keep the default, which has none.
    func joinedActivityComponentIDs() async throws -> [UUID: [UUID]]
}

extension ActivityStore {
    /// None; see ``joinedActivityComponentIDs()``.
    public func joinedActivityComponentIDs() async throws -> [UUID: [UUID]] { [:] }

    /// Does nothing; see ``backfillBestEfforts()``.
    public func backfillBestEfforts() async throws -> Int { 0 }

    /// None; see ``workoutsWithoutWeather()``.
    public func workoutsWithoutWeather() async throws -> [UUID: UUID] { [:] }

    /// Does nothing; see ``setWeather(_:)``.
    public func setWeather(_ weather: [UUID: Weather]) async throws -> Int { 0 }

    /// None; see ``workoutsWithoutHeartRateSensors()``.
    public func workoutsWithoutHeartRateSensors() async throws -> [UUID: UUID] { [:] }

    /// Does nothing; see ``setHeartRateSensors(_:)``.
    public func setHeartRateSensors(_ sensors: [UUID: [HeartRateSensor]]) async throws -> Int { 0 }

    /// None; see ``activitiesMissingSeries()``.
    public func activitiesMissingSeries() async throws -> [MissingSeries] { [] }

    public func latestActivityStart() async throws -> Date? {
        try await activityListItems(in: Date.distantPast...Date.distantFuture).map(\.start).max()
    }

    /// Does nothing; see ``setSeries(_:)``.
    public func setSeries(_ updates: [UUID: SeriesUpdate]) async throws -> Int { 0 }

    /// None; see ``dismissedOverlaps()``.
    public func dismissedOverlaps() async throws -> Set<DismissedOverlap> { [] }

    /// Throws; see ``dismissOverlap(_:)``.
    public func dismissOverlap(_ overlap: DismissedOverlap) async throws { throw DismissedOverlap.UnsupportedStore() }
}

extension ActivityStore {
    /// Default ``activities(ids:)``: one ``activity(id:)`` lookup per id. Stores that can fetch
    /// several records at once should override it.
    public func activities(ids: [UUID]) async throws -> [UUID: Activity] {
        var result: [UUID: Activity] = [:]
        for id in ids {
            if let activity = try await activity(id: id) { result[id] = activity }
        }
        return result
    }
}

extension ActivityStore {
    /// Default ``activitySources()``: every activity ``activities(in:)`` shows over all time, plus
    /// the pieces of each one that is a join.
    public func activitySources() async throws -> [ActivitySourceEntry] {
        var result: [UUID: ActivitySourceEntry] = [:]
        for activity in try await activities(in: Date.distantPast...Date.distantFuture) {
            result[activity.id] = ActivitySourceEntry(activity)
            for component in try await components(ofJoinedActivity: activity.id) {
                result[component.id] = ActivitySourceEntry(component)
            }
        }
        return result.values.sorted { $0.start > $1.start }
    }
}

extension ActivityStore {
    public func powerEffortActivities(in range: ClosedRange<Date>) async throws -> [Activity] {
        try await activities(in: range).filter { $0.powerEfforts != nil }
    }

    public func bestEffortActivities(in range: ClosedRange<Date>) async throws -> [Activity] {
        try await activities(in: range).filter { $0.bestEfforts != nil }
    }

    public func activityListItems(in range: ClosedRange<Date>) async throws -> [ActivityListItem] {
        try await activities(in: range).map(ActivityListItem.init)
    }
}
