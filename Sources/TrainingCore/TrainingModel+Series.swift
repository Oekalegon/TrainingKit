import Foundation

/// What one ``TrainingModel/backfillSeries(using:limit:asOf:)`` pass did.
public struct SeriesBackfillResult: Sendable, Hashable {
    /// How many activities got a series.
    public var updated: Int
    /// How many activities are still to be handled: those beyond the limit, and workouts the reader
    /// left to be asked again.
    public var remaining: Int

    /// Creates a result.
    ///
    /// - Parameters:
    ///   - updated: How many activities got a series.
    ///   - remaining: How many are still to be handled.
    public init(updated: Int = 0, remaining: Int = 0) {
        self.updated = updated
        self.remaining = remaining
    }
}

/// The elevation and cadence series of activities imported before they were read.
extension TrainingModel {
    /// Fills in ``Activity/elevationSamples``, ``Activity/cadenceSamples`` and
    /// ``Activity/recordedElevation`` where they were never read, and reloads ``activities``.
    ///
    /// Elevation comes from the stored route, so run it after
    /// ``catchUpRoutes(using:limit:)``: an activity whose route hasn't been looked for yet is left for
    /// a later pass. A join takes its pieces' series. Serialized with imports through the same queue.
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
            let withoutRoute = try await routeStore?.activityIDsCheckedWithoutRoute() ?? []

            func workoutID(_ entry: MissingSeries) -> UUID? {
                guard reader != nil, entry.lacksCadence, case .healthKit(let id) = entry.source else { return nil }
                return id
            }
            let candidates = try await store.activitiesMissingSeries()
                .filter {
                    ($0.lacksElevation && (withRoute.contains($0.activityID) || withoutRoute.contains($0.activityID)))
                        || workoutID($0) != nil
                }
                .sorted { $0.start > $1.start }
            let pass = Array(candidates.prefix(max(0, limit ?? candidates.count)))
            result.remaining = candidates.count - pass.count

            var updated: [UUID] = []
            // Small batches, so an interrupted pass keeps what it did.
            for first in stride(from: 0, to: pass.count, by: 20) {
                try Task.checkCancellation()
                let batch = pass[first..<min(first + 20, pass.count)]
                let ids = batch.compactMap(workoutID)
                let read = ids.isEmpty ? [:] : try await reader?.series(ofWorkouts: ids) ?? [:]
                var updates: [UUID: SeriesUpdate] = [:]
                for entry in batch {
                    var update = SeriesUpdate()
                    if entry.lacksElevation {
                        if withRoute.contains(entry.activityID) {
                            if let route = try await routeStore?.route(activityID: entry.activityID) {
                                update.elevationSamples = ElevationSample.samples(from: route.points)
                            }
                        } else if withoutRoute.contains(entry.activityID) {
                            update.elevationSamples = []
                        }
                    }
                    if let id = workoutID(entry) {
                        if let series = read[id] {
                            update.cadenceSamples = series.cadence
                            update.recordedElevation = series.recordedElevation
                        } else {
                            result.remaining += 1
                        }
                    }
                    if update != SeriesUpdate() { updates[entry.activityID] = update }
                }
                result.updated += try await store.setSeries(updates)
                updated += updates.keys
            }

            guard result.updated > 0 else { return }
            let rebuiltDays = try await self.refreshJoins(containing: updated)
            if let day = rebuiltDays.min() {
                try await self.reloadAfterJoinChange(from: day, asOf: today)
            } else if let range = self.loadedRange {
                self.activities = try await store.activities(in: range)
            }
        }
        return result
    }
}
