import Foundation
import Testing
@testable import TrainingCore

private let start = Date(timeIntervalSince1970: 1_700_000_000)

/// A run of `seconds` with 200 W throughout and a heart rate of `first` bpm until the middle of what is counted and
/// `second` after it, with a read every second and a power reading every 5.
private func run(seconds: Double = 4_200, first: Double, second: Double, watts: Double = 200) -> Activity {
    var activity = Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: seconds)
    // What counts is 600 to `seconds`; its middle is the change.
    let middle = (600 + seconds) / 2
    activity.heartRate = (0..<Int(seconds)).map {
        HeartRateSample(time: start.addingTimeInterval(Double($0)), bpm: Double($0) < middle ? first : second)
    }
    activity.powerSamples = stride(from: 0, to: Int(seconds), by: 5).map {
        PowerSample(time: start.addingTimeInterval(Double($0)), watts: watts)
    }
    return activity
}

@Suite("Power decoupling (IOS-188)")
struct PowerDecouplingTests {
    private let calculator = PowerDecouplingCalculator()

    @Test("a heart rate that drifts up against steady power is decoupling by how much efficiency was lost")
    func drift() throws {
        let result = try #require(calculator.decoupling(of: run(first: 140, second: 147)))
        #expect(abs(result.firstHalfEfficiency - 200.0 / 140) < 0.001)
        #expect(abs(result.secondHalfEfficiency - 200.0 / 147) < 0.001)
        #expect(abs(result.percent - 100 * (1 - 140.0 / 147)) < 0.01)
    }

    @Test("a steady heart rate is no decoupling, and one that falls is negative")
    func steady() throws {
        #expect(abs(try #require(calculator.decoupling(of: run(first: 140, second: 140))).percent) < 0.001)
        #expect(try #require(calculator.decoupling(of: run(first: 140, second: 133))).percent < 0)
    }

    @Test("a short run, one without power or heart rate, or with too few readings has none")
    func none() {
        #expect(calculator.decoupling(of: run(seconds: 3_000, first: 140, second: 147)) == nil)
        var noPower = run(first: 140, second: 147)
        noPower.powerSamples = nil
        #expect(calculator.decoupling(of: noPower) == nil)
        var noHeartRate = run(first: 140, second: 147)
        noHeartRate.heartRate = []
        #expect(calculator.decoupling(of: noHeartRate) == nil)
        var sparse = run(first: 140, second: 147)
        sparse.powerSamples = sparse.powerSamples?.filter { $0.time.timeIntervalSince(start) < 900 }
        #expect(calculator.decoupling(of: sparse) == nil)
    }

    @Test("the warm-up is left out of the first half")
    func warmUp() throws {
        var activity = run(first: 140, second: 140)
        // A heart rate of 100 for the first ten minutes would pull the first half's heart rate down if it counted.
        activity.heartRate = activity.heartRate.map {
            $0.time.timeIntervalSince(start) < 600 ? HeartRateSample(time: $0.time, bpm: 100) : $0
        }
        #expect(abs(try #require(calculator.decoupling(of: activity)).percent) < 0.001)
    }
}
