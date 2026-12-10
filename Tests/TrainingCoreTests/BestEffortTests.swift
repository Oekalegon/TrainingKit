import Foundation
import Testing
@testable import TrainingCore

@Suite("Best efforts (IOS-139)")
struct BestEffortTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    /// A run sampled every `step` seconds, holding each stretch's speed for its duration.
    private func run(_ stretches: [(seconds: Double, speed: Double)], step: Double = 5, sport: Sport = .running) -> Activity {
        var samples = [SpeedSample(time: start, metersPerSecond: stretches[0].speed)]
        var elapsed = 0.0
        for stretch in stretches {
            for _ in 0..<Int(stretch.seconds / step) {
                elapsed += step
                samples.append(SpeedSample(time: start.addingTimeInterval(elapsed), metersPerSecond: stretch.speed))
            }
        }
        return Activity(source: .manual, sport: sport, start: start, duration: elapsed, speed: samples)
    }

    private func effort(_ distance: BestEffortDistance, in activity: Activity) -> BestEffort? {
        BestEffortCalculator().bestEfforts(of: activity).first { $0.distance == distance }
    }

    @Test("a distance that fits exactly is the whole run")
    func exactFit() throws {
        let activity = run([(seconds: 200, speed: 5)])
        let best = try #require(effort(.kilometer1, in: activity))
        #expect(best.startOffset == 0)
        #expect(abs(best.duration - 200) < 0.001)
    }

    @Test("a distance just over the total has no entry")
    func justOver() {
        let activity = run([(seconds: 195, speed: 5)])
        #expect(effort(.kilometer1, in: activity) == nil)
        #expect(BestEffortCalculator().bestEfforts(of: activity).map(\.distance) == [.meters400, .meters800])
    }

    @Test("the fastest stretch is found where it was run")
    func fastStretch() throws {
        let activity = run([(seconds: 300, speed: 3), (seconds: 100, speed: 5), (seconds: 300, speed: 3)])
        let best = try #require(effort(.meters400, in: activity))
        #expect(abs(best.duration - 80) < 0.001)
        #expect(abs(best.startOffset - 305) < 10)
    }

    @Test("a pause adds no distance, and its time counts against an effort that spans it")
    func pause() throws {
        let first = run([(seconds: 100, speed: 4)])
        let second = (0...20).map {
            SpeedSample(time: start.addingTimeInterval(400 + Double($0) * 5), metersPerSecond: 4)
        }
        let activity = Activity(source: .manual, sport: .running, start: start, duration: 500, speed: first.speed + second)
        // 400 m either side of the pause: 100 s each, and 800 m only across it.
        #expect(abs(try #require(effort(.meters400, in: activity)).duration - 100) < 0.001)
        #expect(abs(try #require(effort(.meters800, in: activity)).duration - 500) < 0.001)
        #expect(effort(.kilometer1, in: activity) == nil)
    }

    @Test("a single stray reading changes nothing, and unusable readings are dropped")
    func spikes() throws {
        var activity = run([(seconds: 400, speed: 3)])
        activity.speed[20] = SpeedSample(time: activity.speed[20].time, metersPerSecond: 80)
        activity.speed[40] = SpeedSample(time: activity.speed[40].time, metersPerSecond: .nan)
        let best = try #require(effort(.meters400, in: activity))
        #expect(abs(best.duration - 400.0 / 3) < 0.001)
    }

    @Test("with noisy speed the window matches an exhaustive search")
    func noise() throws {
        var state: UInt64 = 42
        func random() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1
            return Double(state >> 11) / Double(UInt64(1) << 53)
        }
        let samples = (0...200).map {
            SpeedSample(time: start.addingTimeInterval(Double($0) * 5), metersPerSecond: 2 + 3 * random())
        }
        let track = DistanceTrack(speed: BestEffortCalculator().cleaned(samples), gapThresholdSeconds: 15)
        let activity = Activity(source: .manual, sport: .running, start: start, duration: 1000, speed: samples)
        let best = try #require(effort(.kilometer1, in: activity))

        var exhaustive = Double.infinity
        for tenth in 0...10_000 {
            let from = start.addingTimeInterval(Double(tenth) / 10)
            guard let to = track.time(reaching: track.meters(at: from) + 1000) else { break }
            exhaustive = min(exhaustive, to.timeIntervalSince(from))
        }
        #expect(best.duration <= exhaustive + 0.001)
        #expect(exhaustive - best.duration < 0.1)
        let covered = track.meters(at: start.addingTimeInterval(best.startOffset + best.duration))
            - track.meters(at: start.addingTimeInterval(best.startOffset))
        #expect(abs(covered - 1000) < 0.001)
    }

    @Test("readings that stay fast for several samples are capped")
    func cap() throws {
        let best = try #require(effort(.meters400, in: run([(seconds: 200, speed: 40)])))
        #expect(abs(best.duration - 400.0 / 12) < 0.001)
    }

    @Test("a downsampled run of exactly 5 km has a 5 km effort")
    func exactDistanceDownsampled() throws {
        let samples = (0...1250).map { SpeedSample(time: start.addingTimeInterval(Double($0)), metersPerSecond: 4) }
            .downsampled(everySeconds: 5)
        let activity = Activity(source: .manual, sport: .running, start: start, duration: 1250, speed: samples)
        let best = try #require(effort(.kilometers5, in: activity))
        #expect(abs(best.duration - 1250) < 0.5)
        #expect(effort(.kilometers10, in: activity) == nil)
    }

    @Test("only running has best efforts")
    func sports() {
        #expect(BestEffortCalculator().bestEfforts(of: run([(seconds: 600, speed: 8)], sport: .cycling)) == [])
        #expect(BestEffortCalculator().bestEfforts(of: Activity(source: .manual, sport: .running, start: start, duration: 60)) == [])
    }

    @Test("an activity saved before best efforts decodes without them, and they round-trip")
    func payload() throws {
        let activity = run([(seconds: 200, speed: 5)]).withBestEfforts
        let data = try JSONEncoder().encode(activity)
        #expect(try JSONDecoder().decode(Activity.self, from: data) == activity)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["bestEfforts"] = nil
        let legacy = try JSONDecoder().decode(Activity.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(legacy.bestEfforts == nil)
    }

    @Test("the store works them out on a write, and again when the activity changes")
    func stored() async throws {
        let store = InMemoryStore()
        var activity = run([(seconds: 200, speed: 5)])
        try await store.upsert([activity])
        #expect(try await store.activity(id: activity.id)?.bestEfforts?.count == 3)

        activity = try #require(try await store.activity(id: activity.id))
        activity.sport = .cycling
        try await store.upsert([activity])
        #expect(try await store.activity(id: activity.id)?.bestEfforts == [])
        #expect(try await store.backfillBestEfforts() == 0)
    }

    @Test("a joined activity gets efforts across its pieces")
    func joined() async throws {
        let store = InMemoryStore()
        let first = run([(seconds: 100, speed: 4)])
        let laterStart = start.addingTimeInterval(130)
        let second = Activity(
            source: .manual, sport: .running, start: laterStart, duration: 100,
            speed: (0...20).map { SpeedSample(time: laterStart.addingTimeInterval(Double($0) * 5), metersPerSecond: 4) }
        )
        try await store.upsert([first, second])
        let merged = Activity.joined(first, second)
        try await store.saveJoin(merged, components: [first.id, second.id], replacing: [])
        let efforts = try await store.activity(id: merged.id)?.bestEfforts
        #expect(efforts?.map(\.distance) == [.meters400, .meters800])
        #expect(abs((efforts?.last?.duration ?? 0) - 230) < 0.001)
    }
}
