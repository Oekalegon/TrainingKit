import Foundation
import Testing
@testable import TrainingCore

private let start = Date(timeIntervalSince1970: 1_700_000_000)

private func elevation(_ meters: [Double], every seconds: TimeInterval = 5, from offset: TimeInterval = 0) -> [ElevationSample] {
    meters.enumerated().map {
        ElevationSample(time: start.addingTimeInterval(offset + Double($0.offset) * seconds), meters: $0.element)
    }
}

@Suite("Ascent and descent")
struct ElevationStatsSamplesTests {
    @Test("a steady climb and descent count in full")
    func climbAndDescent() {
        let stats = ElevationStats(samples: elevation([10, 11, 12, 20, 30, 25, 18]))
        #expect(stats == ElevationStats(gainMeters: 20, lossMeters: 12, minMeters: 10, maxMeters: 30))
    }

    @Test("noise smaller than the threshold adds nothing, and doesn't break up a climb")
    func noise() {
        #expect(ElevationStats(samples: elevation([100, 101, 99.5, 101, 100]))?.gainMeters == 0)
        let climb = ElevationStats(samples: elevation([100, 105, 103, 110, 108, 115]))
        #expect(climb?.gainMeters == 15)
        #expect(climb?.lossMeters == 0)
        let strict = ElevationStats(samples: elevation([100, 105, 103, 110]), thresholdMeters: 1)
        #expect(strict?.gainMeters == 12)
        #expect(strict?.lossMeters == 2)
    }

    @Test("a small first move in the wrong direction doesn't set the start of the climb")
    func startsAtLowest() {
        #expect(ElevationStats(samples: elevation([10, 8, 20]))?.gainMeters == 12)
    }

    @Test("drift across a pause isn't counted")
    func pause() {
        let samples = elevation([50, 60]) + elevation([90, 80], from: 600)
        let stats = ElevationStats(samples: samples.shuffled())
        #expect(stats == ElevationStats(gainMeters: 10, lossMeters: 10, minMeters: 50, maxMeters: 90))
    }

    @Test("an hour of jitter on a flat route adds almost no climb")
    func seededNoise() throws {
        var state: UInt64 = 42
        // A fixed linear congruential generator: up to 1.2 m either side of 20 m, a point a second.
        let points = (0..<3_600).map { second -> RoutePoint in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let jitter = Double(state >> 11) / Double(1 << 53) * 2.4 - 1.2
            return RoutePoint(
                latitude: 52, longitude: 5, altitude: 20 + jitter, timestamp: start.addingTimeInterval(Double(second))
            )
        }
        let stats = try #require(ElevationStats(samples: ElevationSample.samples(from: points)))
        #expect(stats.gainMeters == 0)
        #expect(stats.lossMeters == 0)
    }

    @Test("a negative threshold counts as zero")
    func negativeThreshold() {
        let samples = elevation([10, 11, 10])
        #expect(ElevationStats(samples: samples, thresholdMeters: -5) == ElevationStats(samples: samples, thresholdMeters: 0))
    }

    @Test("no samples give no summary")
    func empty() {
        #expect(ElevationStats(samples: []) == nil)
    }

    @Test("a route's altitudes are averaged into windows, skipping points without one")
    func fromRoute() {
        let points = [(0.0, 10.0), (1, 12), (2, nil), (6, 20)].map {
            RoutePoint(latitude: 52, longitude: 5, altitude: $0.1, timestamp: start.addingTimeInterval($0.0))
        }
        #expect(ElevationSample.samples(from: points) == [
            ElevationSample(time: start.addingTimeInterval(0.5), meters: 11),
            ElevationSample(time: start.addingTimeInterval(6), meters: 20),
        ])
    }

    @Test("cadence readings are averaged and summarized, leaving out standing still")
    func cadence() {
        let samples = CadenceSample.averaged([
            (start, 80), (start.addingTimeInterval(1), 90), (start.addingTimeInterval(12), 0),
            (start.addingTimeInterval(25), 100),
        ])
        #expect(samples.map(\.perMinute) == [85, 100])
        #expect(CadenceStats(samples: samples) == CadenceStats(min: 85, max: 100, mean: 92.5, median: 92.5))
        #expect(CadenceStats(samples: []) == nil)
    }
}

@Suite("Running dynamics (IOS-129)")
struct RunningDynamicsTests {
    private func sample(_ offset: TimeInterval, _ value: Double) -> RunningDynamicsSample {
        RunningDynamicsSample(time: start.addingTimeInterval(offset), value: value)
    }

    @Test("readings are averaged into windows, leaving out zero, negative and non-finite ones")
    func averaging() {
        let readings: [(time: Date, value: Double)] = [
            (start.addingTimeInterval(12), 8), (start, 10), (start.addingTimeInterval(4), 12),
            (start.addingTimeInterval(5), 0), (start.addingTimeInterval(6), -3), (start.addingTimeInterval(7), .nan),
        ]
        let averaged = RunningDynamicsSample.averaged(readings)
        #expect(averaged.map(\.value) == [11, 8])
        #expect(averaged[0].time == start.addingTimeInterval(2))
        #expect(RunningDynamicsSample.averaged([]).isEmpty)
    }

    @Test("a join puts both pieces' dynamics in time order, nil only when neither was read")
    func join() {
        func run(at offset: TimeInterval, dynamics: RunningDynamicsSeries?) -> Activity {
            Activity(
                source: .manual, sport: .running, start: start.addingTimeInterval(offset), duration: 600,
                runningDynamics: dynamics
            )
        }
        let first = run(at: 0, dynamics: RunningDynamicsSeries(strideLength: [sample(0, 1.0)]))
        let second = run(at: 700, dynamics: RunningDynamicsSeries(
            verticalOscillation: [sample(700, 8)], strideLength: [sample(700, 1.2)]
        ))
        let joined = Activity.joined(second, first)
        #expect(joined.runningDynamics?.strideLength.map(\.value) == [1.0, 1.2])
        #expect(joined.runningDynamics?.verticalOscillation.map(\.value) == [8])
        #expect(joined.runningDynamics?.groundContactTime.isEmpty == true)
        #expect(Activity.joined(run(at: 0, dynamics: nil), run(at: 700, dynamics: nil)).runningDynamics == nil)
    }

    @Test("an activity stored without dynamics decodes as never read, and with them round-trips")
    func coding() throws {
        var activity = Activity(source: .manual, sport: .running, start: start, duration: 600)
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        #expect(try decoder.decode(Activity.self, from: encoder.encode(activity)).runningDynamics == nil)
        activity.apply(SeriesUpdate(runningDynamics: RunningDynamicsSeries(groundContactTime: [sample(0, 240)])))
        #expect(try decoder.decode(Activity.self, from: encoder.encode(activity)).runningDynamics == activity.runningDynamics)
    }

    @Test("applying an update without dynamics leaves what is stored")
    func applyKeeps() {
        var activity = Activity(source: .manual, sport: .running, start: start, duration: 600)
        let dynamics = RunningDynamicsSeries(strideLength: [sample(0, 1.1)])
        activity.apply(SeriesUpdate(runningDynamics: dynamics))
        activity.apply(SeriesUpdate(cadenceSamples: []))
        #expect(activity.runningDynamics == dynamics)
    }
}

@Suite("Activity series")
struct ActivitySeriesTests {
    private struct Reader: WorkoutSeriesReading {
        let found: [UUID: WorkoutSeries]
        func series(ofWorkouts ids: [UUID]) async throws -> [UUID: WorkoutSeries] {
            found.filter { ids.contains($0.key) }
        }
    }

    /// Remembers what it was asked for.
    private final class AskedReader: WorkoutSeriesReading, @unchecked Sendable {
        var asked: [WorkoutSeriesKinds] = []
        let series: WorkoutSeries
        init(series: WorkoutSeries) { self.series = series }
        func series(ofWorkouts ids: [UUID]) async throws -> [UUID: WorkoutSeries] {
            try await series(ofWorkouts: ids, wanting: .all)
        }
        func series(ofWorkouts ids: [UUID], wanting kinds: WorkoutSeriesKinds) async throws -> [UUID: WorkoutSeries] {
            asked.append(kinds)
            return Dictionary(uniqueKeysWithValues: ids.map { ($0, series) })
        }
    }

    private func run(at offset: TimeInterval = 0, source: ActivitySource? = nil) -> Activity {
        Activity(
            source: source ?? .healthKit(UUID()), sport: .running, start: start.addingTimeInterval(offset), duration: 600
        )
    }

    private let cadence = [CadenceSample(time: start, perMinute: 170)]

    private func route(of activity: Activity) -> ActivityRoute {
        ActivityRoute(activityID: activity.id, points: [10.0, 30].enumerated().map {
            RoutePoint(
                latitude: 52, longitude: 5, altitude: $0.element,
                timestamp: activity.start.addingTimeInterval(Double($0.offset) * 5)
            )
        })
    }

    @MainActor
    private func model(_ store: InMemoryStore) -> TrainingModel {
        TrainingModel(
            stores: StoreSet(
                activityStore: store, planStore: store, workoutStore: store, cycleStore: store,
                raceStore: store, athleteStore: store, routeStore: store
            ),
            athlete: .fixture()
        )
    }

    @Test("an activity stored without series decodes as never read")
    func decoding() throws {
        let decoded = try JSONDecoder().decode(Activity.self, from: JSONEncoder().encode(run()))
        #expect(decoded.elevationSamples == nil)
        #expect(decoded.cadenceSamples == nil)
        var full = run()
        full.apply(SeriesUpdate(
            elevationSamples: elevation([1, 9]), cadenceSamples: cadence,
            recordedElevation: RecordedElevation(gainMeters: 40, lossMeters: nil)
        ))
        #expect(try JSONDecoder().decode(Activity.self, from: JSONEncoder().encode(full)) == full)
        #expect(full.elevation?.gainMeters == 8)
        #expect(full.cadence?.mean == 170)
    }

    @Test("a join puts both pieces' series in time order and adds the device's totals")
    func join() {
        var first = run()
        first.apply(SeriesUpdate(
            elevationSamples: elevation([1, 2]), recordedElevation: RecordedElevation(gainMeters: 4, lossMeters: nil)
        ))
        var second = run(at: 700)
        second.apply(SeriesUpdate(
            elevationSamples: elevation([3], from: 700), recordedElevation: RecordedElevation(gainMeters: 6, lossMeters: 1)
        ))
        let joined = Activity.joined(second, first)
        #expect(joined.elevationSamples?.map(\.meters) == [1, 2, 3])
        #expect(joined.cadenceSamples == nil)
        #expect(joined.recordedElevation == RecordedElevation(gainMeters: 10, lossMeters: nil))
    }

    @Test("the backfill takes elevation from stored routes and cadence from the reader, and leaves the rest unread")
    @MainActor
    func backfill() async throws {
        let workoutID = UUID()
        let routed = run(source: .healthKit(workoutID))
        let indoor = run(at: 3_600)
        let unchecked = run(at: 7_200)
        let store = InMemoryStore()
        try await store.upsert([routed, indoor, unchecked])
        try await store.saveRoute(route(of: routed))
        try await store.markCheckedWithoutRoute([indoor.id])
        let recorded = RecordedElevation(gainMeters: 55, lossMeters: 50)
        let dynamics = RunningDynamicsSeries(strideLength: [RunningDynamicsSample(time: start, value: 1.1)])
        let reader = Reader(found: [workoutID: WorkoutSeries(
            cadence: cadence, runningDynamics: dynamics, recordedElevation: recorded, power: []
        )])
        let model = model(store)

        // The two other workouts aren't answered, so they are still to be asked about.
        #expect(try await model.backfillSeries(using: reader) == SeriesBackfillResult(updated: 1, remaining: 2))
        let first = try #require(try await store.activity(id: routed.id))
        #expect(first.elevation?.gainMeters == 20)
        #expect(first.cadenceSamples == cadence)
        #expect(first.runningDynamics == dynamics)
        #expect(first.powerSamples == [])
        #expect(first.recordedElevation == recorded)
        #expect(try await store.activity(id: indoor.id)?.elevationSamples == nil)
        #expect(try await store.activity(id: unchecked.id)?.elevationSamples == nil)
        #expect(try await model.backfillSeries(using: reader) == SeriesBackfillResult(updated: 0, remaining: 2))
    }

    @Test("the backfill asks only for what is missing, and leaves stored cadence and totals alone (IOS-129)")
    @MainActor
    func backfillWantsOnlyMissing() async throws {
        let workoutID = UUID()
        var stored = run(source: .healthKit(workoutID))
        stored.apply(SeriesUpdate(
            elevationSamples: [], cadenceSamples: cadence, recordedElevation: RecordedElevation(gainMeters: 1, lossMeters: 2),
            powerSamples: []
        ))
        let store = InMemoryStore()
        try await store.upsert([stored])
        let dynamics = RunningDynamicsSeries(strideLength: [RunningDynamicsSample(time: start, value: 1.2)])
        let reader = AskedReader(series: WorkoutSeries(
            cadence: [CadenceSample(time: start, perMinute: 1)], runningDynamics: dynamics,
            recordedElevation: RecordedElevation(gainMeters: 99, lossMeters: 99)
        ))

        try await model(store).backfillSeries(using: reader)

        #expect(reader.asked == [.runningDynamics])
        let result = try #require(try await store.activity(id: stored.id))
        #expect(result.runningDynamics == dynamics)
        #expect(result.cadenceSamples == cadence)
        #expect(result.recordedElevation == RecordedElevation(gainMeters: 1, lossMeters: 2))
    }

    @Test("a workout the reader couldn't read yet stays to be asked about, and nothing is written for it")
    @MainActor
    func backfillUnreadable() async throws {
        let workoutID = UUID()
        var stored = run(source: .healthKit(workoutID))
        stored.apply(SeriesUpdate(elevationSamples: [], cadenceSamples: cadence))
        let store = InMemoryStore()
        try await store.upsert([stored])
        // Access to the running types isn't granted yet: the reader answers with nothing for them.
        let reader = AskedReader(series: WorkoutSeries())

        let result = try await model(store).backfillSeries(using: reader)

        #expect(result == SeriesBackfillResult(updated: 0, remaining: 1))
        #expect(try await store.activity(id: stored.id)?.runningDynamics == nil)
        #expect(try await store.activitiesMissingSeries().map(\.lacksRunningDynamics) == [true])
    }

    @Test("the in-memory store lists an activity until its running dynamics are set")
    func inMemoryMissing() async throws {
        let activity = run()
        let store = InMemoryStore()
        try await store.upsert([activity])
        _ = try await store.setSeries([activity.id: SeriesUpdate(elevationSamples: [], cadenceSamples: [])])
        #expect(try await store.activitiesMissingSeries().map(\.lacksRunningDynamics) == [true])
        _ = try await store.setSeries([activity.id: SeriesUpdate(runningDynamics: RunningDynamicsSeries(), powerSamples: [])])
        #expect(try await store.activitiesMissingSeries().isEmpty)
    }

    @Test("the backfill handles the newest first up to its limit, and rebuilds a join")
    @MainActor
    func limitAndJoin() async throws {
        let first = run(), second = run(at: 700)
        let store = InMemoryStore()
        try await store.upsert([first, second])
        let joined = try #require(Activity.joined([first, second]))
        try await store.saveJoin(joined, components: [first.id, second.id], replacing: [])
        try await store.saveRoute(route(of: first))
        try await store.saveRoute(route(of: second))
        let model = model(store)

        #expect(try await model.backfillSeries(using: nil, limit: 1) == SeriesBackfillResult(updated: 1, remaining: 1))
        #expect(try await store.activity(id: second.id)?.elevation?.gainMeters == 20)
        #expect(try await model.backfillSeries(using: nil) == SeriesBackfillResult(updated: 1, remaining: 0))
        #expect(try await store.activity(id: joined.id)?.elevationSamples?.count == 4)
    }

    /// Fails whenever it is asked about `failing`, like HealthKit on a locked phone.
    private struct FailingReader: WorkoutSeriesReading {
        struct Locked: Error {}
        let failing: UUID
        func series(ofWorkouts ids: [UUID]) async throws -> [UUID: WorkoutSeries] {
            if ids.contains(failing) { throw Locked() }
            return Dictionary(uniqueKeysWithValues: ids.map { ($0, WorkoutSeries(cadence: [])) })
        }
    }

    @Test("a route found after an activity was marked routeless still gives it elevation")
    @MainActor
    func routeFoundLater() async throws {
        let activity = run()
        let store = InMemoryStore()
        try await store.upsert([activity])
        try await store.markCheckedWithoutRoute([activity.id])
        let model = model(store)
        try await model.backfillSeries(using: nil)

        try await store.unmarkCheckedWithoutRoute([activity.id])
        try await store.saveRoute(route(of: activity))
        try await model.backfillSeries(using: nil)

        #expect(try await store.activity(id: activity.id)?.elevationSamples?.count == 2)
    }

    @Test("a read that fails keeps all elevation, and the joins of what was done are rebuilt")
    @MainActor
    func failedRead() async throws {
        let failing = UUID()
        // Newest first in batches of 20: the join's pieces are in the first, the failure in the second.
        let newer = (0..<21).map { run(at: Double($0) * 700) }
        let oldest = run(at: -100_000, source: .healthKit(failing))
        let store = InMemoryStore()
        try await store.upsert(newer + [oldest])
        let joined = try #require(Activity.joined([newer[19], newer[20]]))
        try await store.saveJoin(joined, components: [newer[19].id, newer[20].id], replacing: [])
        for activity in newer + [oldest] { try await store.saveRoute(route(of: activity)) }
        let model = model(store)

        await #expect(throws: FailingReader.Locked.self) {
            try await model.backfillSeries(using: FailingReader(failing: failing))
        }

        #expect(try await store.activity(id: oldest.id)?.elevationSamples?.count == 2)
        let join = try #require(try await store.activity(id: joined.id))
        #expect(join.elevationSamples?.count == 4)
        #expect(join.cadenceSamples == [])
    }

    @Test("a re-import that reads no series keeps the stored ones")
    @MainActor
    func reimport() async throws {
        let source = ActivitySource.healthKit(UUID())
        var stored = run(source: source)
        stored.apply(SeriesUpdate(
            elevationSamples: elevation([1, 9]), cadenceSamples: cadence,
            runningDynamics: RunningDynamicsSeries(strideLength: [RunningDynamicsSample(time: start, value: 1.1)]),
            recordedElevation: RecordedElevation(gainMeters: 8, lossMeters: 0)
        ))
        let store = InMemoryStore()
        try await store.upsert([stored])
        var again = Activity(id: stored.id, source: source, sport: .running, start: stored.start, duration: 600)
        again.cadenceSamples = []
        again.runningDynamics = RunningDynamicsSeries()
        let model = model(store)

        try await model.importActivities(from: StubImporter(activities: [again]), asOf: start)

        let result = try #require(try await store.activity(id: stored.id))
        #expect(result.elevationSamples == stored.elevationSamples)
        #expect(result.elevation == stored.elevation)
        #expect(result.cadenceSamples == cadence)
        #expect(result.cadence == stored.cadence)
        #expect(result.runningDynamics == stored.runningDynamics)
        #expect(result.recordedElevation == stored.recordedElevation)
    }

    private struct StubImporter: ActivityImporting {
        let activities: [Activity]
        func importActivities(since anchor: ImportAnchor?) async throws -> ImportResult {
            ImportResult(upserted: activities, deletedSources: [], anchor: ImportAnchor(data: Data()))
        }
    }
}
