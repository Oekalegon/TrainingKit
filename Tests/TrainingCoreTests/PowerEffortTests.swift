import Foundation
import Testing
@testable import TrainingCore

private let start = Date(timeIntervalSince1970: 1_700_000_000)

/// Five-second power samples: `parts` is (seconds, watts) in order, from `offset`.
private func power(_ parts: [(TimeInterval, Double)], from offset: TimeInterval = 0) -> [PowerSample] {
    var result: [PowerSample] = []
    var time = offset
    for (seconds, watts) in parts {
        for _ in 0..<Int(seconds / 5) {
            result.append(PowerSample(time: start.addingTimeInterval(time), watts: watts))
            time += 5
        }
    }
    return result
}

/// One heart-rate reading a second: `parts` is (seconds, bpm) in order.
private func heartRate(_ parts: [(TimeInterval, Double)]) -> [HeartRateSample] {
    var result: [HeartRateSample] = []
    var time = 0.0
    for (seconds, bpm) in parts {
        for _ in 0..<Int(seconds) {
            result.append(HeartRateSample(time: start.addingTimeInterval(time), bpm: bpm))
            time += 1
        }
    }
    return result
}

private func activity(power: [PowerSample], heartRate: [HeartRateSample] = []) -> Activity {
    var activity = Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 3_600)
    activity.heartRate = heartRate
    activity.powerSamples = power
    return activity
}

@Suite("Power efforts (IOS-185)")
struct PowerEffortTests {
    @Test("without power there are no efforts")
    func noPower() {
        #expect(PowerEffortCalculator().efforts(of: activity(power: [])) == nil)
        var none = activity(power: [])
        none.powerSamples = nil
        #expect(PowerEffortCalculator().efforts(of: none) == nil)
    }

    @Test("the best mean power is the highest held for each duration the activity is long enough for")
    func bestMeanPowers() throws {
        // 10 min at 200 W, 20 min at 300 W, 10 min at 200 W: 40 minutes.
        let run = activity(
            power: power([(600, 200), (1_200, 300), (600, 200)]),
            heartRate: heartRate([(600, 130), (1_200, 168), (600, 140)]))
        let efforts = try #require(PowerEffortCalculator().efforts(of: run))
        let byDuration = Dictionary(uniqueKeysWithValues: efforts.bestMeanPowers.map { ($0.durationSeconds, $0) })

        #expect(Set(byDuration.keys) == [180, 300, 600, 1_200, 1_800])
        #expect(byDuration[180]?.watts == 300)
        #expect(byDuration[1_200]?.watts == 300)
        #expect(byDuration[1_200]?.startOffset == 600)
        let thirtyMinutes: Double = try #require(byDuration[1_800]?.watts)
        let expected: Double = (300.0 * 20.0 + 200.0 * 10.0) / 30.0
        #expect(abs(thirtyMinutes - expected) < 1e-9)
        #expect(byDuration[1_200]?.endHeartRate == 168)
    }

    @Test("an effort doesn't reach across a pause")
    func pauseBreaksAnEffort() throws {
        // Two ten-minute stretches at 300 W, two minutes apart: never twenty minutes in a row.
        let samples = power([(600, 300)]) + power([(600, 300)], from: 720)
        let efforts = try #require(PowerEffortCalculator().efforts(of: activity(power: samples)))
        let durations = efforts.bestMeanPowers.map(\.durationSeconds)
        #expect(durations.contains(600))
        #expect(!durations.contains(1_200))
    }

    @Test("a steady stretch is long enough, after the first ten minutes, and has the heart rate from a minute in")
    func steadyStretch() throws {
        // A varying ten minutes, then 15 minutes at 250 W, the heart rate at 140 for the first minute and 160 after.
        let varying: [(TimeInterval, Double)] = (0..<60).map { (10.0, $0 % 2 == 0 ? 150.0 : 350.0) }
        let run = activity(
            power: power(varying + [(900, 250)]),
            heartRate: heartRate([(600, 130), (60, 140), (840, 160)]))
        let stretches = try #require(PowerEffortCalculator().efforts(of: run)).steadyStretches

        let stretch = try #require(stretches.first { $0.meanWatts > 245 && $0.duration >= 600 })
        #expect(stretch.startOffset >= 600)
        #expect(abs(stretch.meanWatts - 250) < 2)
        #expect(stretch.meanHeartRate == 160)
        #expect(stretch.meanSpeed == nil)
        #expect(stretch.meanGrade == nil)
    }

    @Test("power that keeps changing has no steady stretch, and nothing steady counts before ten minutes")
    func notSteady() throws {
        let surging: [(TimeInterval, Double)] = (0..<120).map { (30.0, $0 % 2 == 0 ? 150.0 : 350.0) }
        let surges = try #require(PowerEffortCalculator().efforts(of: activity(power: power(surging))))
        #expect(surges.steadyStretches.isEmpty)

        let early = try #require(PowerEffortCalculator().efforts(of: activity(power: power([(540, 250)]))))
        #expect(early.steadyStretches.isEmpty)
    }

    @Test("a steady stretch stops at 75 minutes, before the heart rate drifts")
    func stopsBeforeDrift() throws {
        let run = activity(power: power([(600, 200), (4_500, 250)]))
        let stretches = try #require(PowerEffortCalculator().efforts(of: run)).steadyStretches
        #expect(stretches.allSatisfy { $0.startOffset + $0.duration <= 4_500 })
        #expect(!stretches.isEmpty)
    }

    @Test("applying power works the efforts out, and a payload keeps them")
    func appliedAndStored() throws {
        var run = Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 3_600)
        #expect(run.powerEfforts == nil)
        run.apply(SeriesUpdate(powerSamples: power([(1_200, 250)])))
        #expect(run.powerEfforts?.bestMeanPowers.isEmpty == false)
        let decoded = try JSONDecoder().decode(Activity.self, from: JSONEncoder().encode(run))
        #expect(decoded.powerEfforts == run.powerEfforts)
    }

    @Test("the in-memory store works the efforts out for an activity that has power without them")
    func backfill() async throws {
        var run = activity(power: power([(1_200, 250)]))
        let store = InMemoryStore()
        try await store.upsert([run])
        run = try #require(try await store.activity(id: run.id))
        #expect(run.powerEfforts != nil)

        // Written without them, as an older version did: the backfill finds it.
        var old = activity(power: power([(1_200, 250)]))
        old.powerEfforts = nil
        try await store.upsert([old])
        #expect(try await store.backfillBestEfforts() >= 0)
        #expect(try await store.activity(id: old.id)?.powerEfforts != nil)
    }
}
