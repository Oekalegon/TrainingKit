import Foundation

/// The elevation, cadence, running-dynamics and power series of activities imported before they were read.
extension TrainingModel {
    /// Fills in ``Activity/elevationSamples``, ``Activity/cadenceSamples``,
    /// ``Activity/runningDynamics``, ``Activity/powerSamples`` and ``Activity/recordedElevation`` where they were never read, and reloads ``activities``.
    ///
    /// Elevation comes from the stored route, so run it after
    /// ``catchUpRoutes(using:limit:)``. An activity without a stored route keeps a `nil` series, even
    /// when it is marked as having none, so a route found later still gives it one. A join takes its
    /// pieces' series.
    ///
    /// All elevation is written before the reader is asked for anything, and joins are rebuilt after
    /// each batch, so a read that throws loses nothing already done. Serialized with imports through
    /// the same queue; cancelling the caller doesn't stop a pass, so bound it with `limit`.
    ///
    /// - Parameters:
    ///   - reader: Reads cadence and the device's elevation totals, e.g. `HealthKitSeriesReader`;
    ///     `nil` fills in elevation only.
    ///   - limit: The most activities to handle in this pass, newest first, or `nil` for all.
    ///   - today: The day to recompute as of, when a join was rebuilt.
    /// - Returns: What the pass did.
    /// - Throws: Whatever the reader or the stores throw.
    @discardableResult
    public func backfillSeries(
        using reader: (any WorkoutSeriesReading)?, limit: Int? = nil, asOf today: Date = .now
    ) async throws -> SeriesBackfillResult {
        var result = SeriesBackfillResult()
        try await runQueued {
            let store = self.stores.activityStore
            let routeStore = self.stores.routeStore
            let withRoute = try await routeStore?.activityIDsWithRoute() ?? []

            func workoutID(_ entry: MissingSeries) -> UUID? {
                guard reader != nil, (entry.lacksCadence || entry.lacksRunningDynamics || entry.lacksPower), case .healthKit(let id) = entry.source else { return nil }
                return id
            }
            let candidates = try await store.activitiesMissingSeries()
                .filter { ($0.lacksElevation && withRoute.contains($0.activityID)) || workoutID($0) != nil }
                .sorted { $0.start > $1.start }
            let pass = Array(candidates.prefix(max(0, limit ?? candidates.count)))
            result.remaining = candidates.count - pass.count

            var updated: Set<UUID> = []
            var rebuiltDays: [Date] = []
            @MainActor func write(_ updates: [UUID: SeriesUpdate]) async throws {
                guard !updates.isEmpty else { return }
                _ = try await store.setSeries(updates)
                updated.formUnion(updates.keys)
                result.updated = updated.count
                rebuiltDays += try await self.refreshJoins(containing: Array(updates.keys))
            }
            func batches(of entries: [MissingSeries]) -> [ArraySlice<MissingSeries>] {
                // Small batches, so an interrupted pass keeps what it did.
                stride(from: 0, to: entries.count, by: 20).map { entries[$0..<min($0 + 20, entries.count)] }
            }
            @MainActor func reload() async throws {
                guard !updated.isEmpty else { return }
                if let day = rebuiltDays.min() {
                    try await self.reloadAfterJoinChange(from: day, asOf: today)
                } else if let range = self.loadedRange {
                    self.activities = try await store.activities(in: range)
                }
            }

            do {
                for batch in batches(of: pass.filter { $0.lacksElevation && withRoute.contains($0.activityID) }) {
                    var updates: [UUID: SeriesUpdate] = [:]
                    for entry in batch {
                        guard let route = try await routeStore?.route(activityID: entry.activityID) else { continue }
                        updates[entry.activityID] = SeriesUpdate(elevationSamples: ElevationSample.samples(from: route.points))
                    }
                    try await write(updates)
                }
                for batch in batches(of: pass.filter { workoutID($0) != nil }) {
                    // Only ask for what the batch lacks: most activities have their cadence already.
                    var wanted: WorkoutSeriesKinds = []
                    if batch.contains(where: \.lacksCadence) { wanted.insert(.cadence) }
                    if batch.contains(where: \.lacksRunningDynamics) { wanted.insert(.runningDynamics) }
                    if batch.contains(where: \.lacksPower) { wanted.insert(.power) }
                    let read = try await reader?.series(ofWorkouts: batch.compactMap(workoutID), wanting: wanted) ?? [:]
                    var updates: [UUID: SeriesUpdate] = [:]
                    for entry in batch {
                        guard let id = workoutID(entry), let series = read[id] else {
                            result.remaining += 1
                            continue
                        }
                        let update = SeriesUpdate(
                            cadenceSamples: entry.lacksCadence ? series.cadence : nil,
                            runningDynamics: entry.lacksRunningDynamics ? series.runningDynamics : nil,
                            recordedElevation: entry.lacksCadence ? series.recordedElevation : nil,
                            powerSamples: entry.lacksPower ? series.power : nil,
                            powerSource: entry.lacksPower ? series.powerSource : nil
                        )
                        // Nothing readable yet (say access to a type is still to be asked): ask again later.
                        guard !update.isEmpty else {
                            result.remaining += 1
                            continue
                        }
                        updates[entry.activityID] = update
                    }
                    try await write(updates)
                }
            } catch {
                // What was written before the failure should still show.
                try? await reload()
                throw error
            }
            try await reload()
        }
        return result
    }
}
