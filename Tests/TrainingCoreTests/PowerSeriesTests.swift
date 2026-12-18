import Foundation
import Testing
@testable import TrainingCore

private let start = Date(timeIntervalSince1970: 1_700_000_000)

/// Samples every five seconds from `offset`, one per watt value.
private func power(_ watts: [Double], from offset: TimeInterval = 0) -> [PowerSample] {
    watts.enumerated().map {
        PowerSample(time: start.addingTimeInterval(offset + Double($0.offset) * PowerSample.windowSeconds), watts: $0.element)
    }
}

@Suite("Power (IOS-128)")
struct PowerSeriesTests {
    @Test("readings are averaged per five seconds, zeros kept and nonsense left out")
    func averaged() {
        let readings: [(time: Date, value: Double)] = [
            (start, 200), (start.addingTimeInterval(1), 220), (start.addingTimeInterval(2), -5),
            (start.addingTimeInterval(6), 0), (start.addingTimeInterval(7), .nan), (start.addingTimeInterval(8), 0),
        ]
        #expect(PowerSample.averaged(readings.shuffled()).map(\.watts) == [210, 0])
    }

    @Test("a steady effort has the same average, maximum and normalized power")
    func steady() throws {
        let stats = try #require(PowerStats(samples: power(Array(repeating: 250, count: 24)).shuffled()))
        #expect(stats.averageWatts == 250)
        #expect(stats.maximumWatts == 250)
        #expect(abs(try #require(stats.normalizedWatts) - 250) < 1e-9)
    }

    @Test("the maximum is held for ten seconds, so one spike doesn't count in full")
    func maximumHeld() throws {
        let stats = try #require(PowerStats(samples: power([200, 200, 600, 200, 200, 400, 400, 200])))
        #expect(stats.maximumWatts == 400)
    }

    @Test("surges raise the normalized power above the average")
    func surges() throws {
        let watts = (0..<48).map { ($0 / 6).isMultiple(of: 2) ? 100.0 : 300.0 }
        let stats = try #require(PowerStats(samples: power(watts)))
        #expect(stats.averageWatts == 200)
        #expect(try #require(stats.normalizedWatts) > 210)
    }

    @Test("a window across a pause isn't counted, and a short series has no normalized power")
    func pauseAndShort() throws {
        let short = try #require(PowerStats(samples: power([300, 100])))
        #expect(short.normalizedWatts == nil)
        #expect(short.maximumWatts == 200)
        let paused = power([100, 100, 100]) + power([100, 100, 100], from: 600)
        #expect(try #require(PowerStats(samples: paused)).normalizedWatts == nil)
        #expect(PowerStats(samples: []) == nil)
    }

    @Test("readings less often than every five seconds, or irregular, still have a maximum and normalized power")
    func sparse() throws {
        let everySix = (0..<40).map { PowerSample(time: start.addingTimeInterval(Double($0) * 6), watts: 250) }
        let steady = try #require(PowerStats(samples: everySix))
        #expect(abs(try #require(steady.normalizedWatts) - 250) < 1e-9)
        #expect(steady.maximumWatts == 250)

        let irregular = (0..<60).map { index in
            PowerSample(time: start.addingTimeInterval(Double(index) * 5 + (index.isMultiple(of: 2) ? 1.5 : -1.5)), watts: 200)
        }
        #expect(try #require(PowerStats(samples: irregular)).normalizedWatts.map { abs($0 - 200) < 1e-9 } == true)
    }

    @Test("a pause shorter than a window still breaks it: no window reaches across")
    func pauseInsideWindow() throws {
        // Two stretches of five samples (25 s), 20 s apart: each is too short for the 30 s window, and none may join them.
        let samples = power([100, 100, 100, 100, 100]) + power([400, 400, 400, 400, 400], from: 40)
        let stats = try #require(PowerStats(samples: samples))
        #expect(stats.normalizedWatts == nil)
        #expect(stats.maximumWatts == 400)
    }

    @Test("power is kept through a payload, and an older payload reads as never read")
    func payload() throws {
        var activity = Activity(source: .healthKit(UUID()), sport: .cycling, start: start, duration: 600)
        activity.apply(SeriesUpdate(powerSamples: power([180, 190])))
        let decoded = try JSONDecoder().decode(Activity.self, from: JSONEncoder().encode(activity))
        #expect(decoded.powerSamples == activity.powerSamples)

        activity.powerSamples = nil
        let legacy = try JSONDecoder().decode(Activity.self, from: JSONEncoder().encode(activity))
        #expect(legacy.powerSamples == nil)
    }

    @Test("a join concatenates its pieces' power")
    func joined() throws {
        var first = Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 60)
        var second = Activity(source: .healthKit(UUID()), sport: .running, start: start.addingTimeInterval(120), duration: 60)
        first.powerSamples = power([300])
        second.powerSamples = power([310], from: 120)
        let joined = try #require(Activity.joined([second, first]))
        #expect(joined.powerSamples?.map(\.watts) == [300, 310])
        first.powerSamples = nil
        second.powerSamples = nil
        #expect(try #require(Activity.joined([first, second])).powerSamples == nil)
    }

    @Test("the in-memory store lists an activity until its power is set")
    func inMemoryMissing() async throws {
        let activity = Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 600)
        let store = InMemoryStore()
        try await store.upsert([activity])
        _ = try await store.setSeries([activity.id: SeriesUpdate(
            elevationSamples: [], cadenceSamples: [], runningDynamics: RunningDynamicsSeries()
        )])
        #expect(try await store.activitiesMissingSeries().map(\.lacksPower) == [true])
        _ = try await store.setSeries([activity.id: SeriesUpdate(powerSamples: [])])
        #expect(try await store.activitiesMissingSeries().isEmpty)
    }

    @Test("a power source is judged by the app that wrote it to Health (IOS-184)")
    func classifiesSources() {
        #expect(PowerSource.source(of: .running, bundleIdentifier: "com.apple.health.1234") == .appleWatch)
        #expect(PowerSource.source(of: .running, bundleIdentifier: "com.stryd.StrydApp") == .stryd)
        #expect(PowerSource.source(of: .running, bundleIdentifier: "com.example.pod", name: "Stryd") == .stryd)
        #expect(PowerSource.source(of: .running, bundleIdentifier: "com.garmin.connect") == .powerMeter)
        // The Watch has no power sensor of its own for a ride: a meter sent it.
        #expect(PowerSource.source(of: .cycling, bundleIdentifier: "com.apple.health.1234") == .powerMeter)
        #expect(PowerSource.source(of: .cycling, bundleIdentifier: "com.stryd.StrydApp") == .stryd)
    }

    @Test("the power source is set by a series update, kept through a payload, and an older payload has none")
    func sourcePayload() throws {
        var activity = Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 600)
        #expect(activity.powerSource == nil)
        #expect(activity.lacksPower)
        activity.apply(SeriesUpdate(powerSamples: power([200, 210])))
        #expect(activity.powerSource == nil)
        #expect(activity.lacksPower)
        activity.apply(SeriesUpdate(powerSource: .stryd))
        #expect(!activity.lacksPower)
        let decoded = try JSONDecoder().decode(Activity.self, from: JSONEncoder().encode(activity))
        #expect(decoded.powerSource == .stryd)

        activity.powerSource = nil
        let legacy = try JSONDecoder().decode(Activity.self, from: JSONEncoder().encode(activity))
        #expect(legacy.powerSource == nil)
        #expect(legacy.powerSamples == activity.powerSamples)
    }

    @Test("an activity without any power has nothing more to read, but one with power and no source does")
    func lacksPowerRules() {
        var activity = Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 600)
        activity.powerSamples = []
        #expect(!activity.lacksPower)
        activity.powerSamples = power([200])
        #expect(activity.lacksPower)
        activity.powerSource = .appleWatch
        #expect(!activity.lacksPower)
    }

    @Test("a join keeps the pieces' power source")
    func joinedSource() throws {
        var first = Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 60)
        var second = Activity(source: .healthKit(UUID()), sport: .running, start: start.addingTimeInterval(120), duration: 60)
        first.powerSamples = power([300])
        second.powerSamples = power([310], from: 120)
        second.powerSource = .stryd
        #expect(try #require(Activity.joined([first, second])).powerSource == .stryd)
        first.powerSource = .appleWatch
        #expect(try #require(Activity.joined([first, second])).powerSource == .appleWatch)
    }

    @Test("the in-memory store lists an activity whose power has no source")
    func inMemorySourceMissing() async throws {
        var activity = Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 600)
        activity.powerSamples = power([200])
        let store = InMemoryStore()
        try await store.upsert([activity])
        #expect(try await store.activitiesMissingSeries().map(\.lacksPower).contains(true))
        _ = try await store.setSeries([activity.id: SeriesUpdate(powerSource: .appleWatch)])
        #expect(try await store.activity(id: activity.id)?.powerSource == .appleWatch)
    }

    @Test("a re-read that finds no power doesn't wipe the power that is stored")
    func emptyReadKeepsPower() {
        var activity = Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 600)
        activity.apply(SeriesUpdate(powerSamples: power([200, 210])))
        activity.apply(SeriesUpdate(powerSamples: []))
        #expect(activity.powerSamples?.count == 2)
        var none = Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 600)
        none.apply(SeriesUpdate(powerSamples: []))
        #expect(none.powerSamples == [])
    }
}
