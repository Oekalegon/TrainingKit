import Foundation
import Testing
@testable import TrainingCore

private let start = Date(timeIntervalSince1970: 1_700_000_000)

/// A run of `seconds` at `speed` m/s whose altitude changes by `grade` per metre; readings every 5 s.
private func run(
    seconds: Int, speed: Double, grade: (Double) -> Double, sport: Sport = .running, altitude: Bool = true
) -> Activity {
    var meters = 0.0
    var height = 100.0
    var speeds: [SpeedSample] = []
    var elevation: [ElevationSample] = []
    for second in stride(from: 0, through: seconds, by: 5) {
        let time = start.addingTimeInterval(Double(second))
        speeds.append(SpeedSample(time: time, metersPerSecond: speed))
        elevation.append(ElevationSample(time: time, meters: height))
        height += grade(meters) * speed * 5
        meters += speed * 5
    }
    var activity = Activity(source: .manual, sport: sport, start: start, duration: Double(seconds), speed: speeds)
    if altitude { activity.elevationSamples = elevation }
    return activity
}

@Suite("Grade cost model")
struct StandardGradeCostModelTests {
    private let model = StandardGradeCostModel()

    @Test("matches the design note's table", arguments: [
        (0.20, 2.50), (0.15, 2.06), (0.10, 1.66), (0.06, 1.37), (0.03, 1.17), (0.0, 1.0),
        (-0.03, 0.93), (-0.06, 0.89), (-0.09, 0.88), (-0.12, 0.89), (-0.15, 0.93), (-0.18, 1.0), (-0.25, 1.0),
    ])
    func table(grade: Double, factor: Double) {
        #expect(abs(model.costFactor(atGrade: grade) - factor) < 0.006)
    }

    @Test("the grade is clamped to ±30 %")
    func clamped() {
        #expect(model.costFactor(atGrade: 0.8) == model.costFactor(atGrade: 0.30))
        #expect(model.costFactor(atGrade: -0.8) == 1)
    }

    @Test("a grade that is not a number reads as flat")
    func notANumber() {
        #expect(model.costFactor(atGrade: .nan) == 1)
        #expect(model.costFactor(atGrade: .infinity) == 1)
    }

    @Test("the factor never goes down uphill and rises smoothly through zero")
    func monotonicUphill() {
        let factors = stride(from: 0.0, through: 0.3, by: 0.01).map { model.costFactor(atGrade: $0) }
        #expect(zip(factors, factors.dropFirst()).allSatisfy { $0 < $1 })
        #expect(abs(model.costFactor(atGrade: 0.0001) - model.costFactor(atGrade: -0.0001)) < 0.005)
    }
}

@Suite("Grade series")
struct GradeSeriesTests {
    @Test("a steady climb reads its grade, and flat ground reads 0")
    func steadyClimb() throws {
        let series = try #require(GradeSeries(activity: run(seconds: 600, speed: 3, grade: { _ in 0.06 })))
        #expect(abs(series.grade(atElapsed: 300, distance: 900) - 0.06) < 0.001)
        let flat = try #require(GradeSeries(activity: run(seconds: 600, speed: 3, grade: { _ in 0 })))
        #expect(flat.grade(atElapsed: 300, distance: 900) == 0)
    }

    @Test("without altitude, or without speed, there is no series")
    func missingData() {
        #expect(GradeSeries(activity: run(seconds: 600, speed: 3, grade: { _ in 0 }, altitude: false)) == nil)
        var noSpeed = run(seconds: 600, speed: 3, grade: { _ in 0.05 })
        noSpeed.speed = []
        #expect(GradeSeries(activity: noSpeed) == nil)
    }

    @Test("a grade is never read across a pause")
    func pause() throws {
        var activity = run(seconds: 300, speed: 3, grade: { _ in 0.05 })
        // A 20 minute pause, then the altitude is 40 m higher.
        let later = run(seconds: 300, speed: 3, grade: { _ in 0.05 })
        let shift = 1200.0
        activity.speed += later.speed.map { SpeedSample(time: $0.time.addingTimeInterval(shift), metersPerSecond: $0.metersPerSecond) }
        activity.elevationSamples? += (later.elevationSamples ?? []).map {
            ElevationSample(time: $0.time.addingTimeInterval(shift), meters: $0.meters + 40)
        }
        let series = try #require(GradeSeries(activity: activity))
        #expect(series.stretches.count == 2)
        #expect(abs(series.grade(atElapsed: 1200, distance: 900) - 0.05) < 0.001)
    }
}

@Suite("Grade-adjusted pace")
struct GradeAdjustedPaceTests {
    @Test("6:00/km up a 6 % climb reads 4:23/km, as in the design note")
    func climb() throws {
        let pace = try #require(GradeAdjustedPace(activity: run(seconds: 900, speed: 1000.0 / 360, grade: { _ in 0.06 })))
        let seconds = try #require(pace.secondsPerKilometer(from: 100, to: 800))
        #expect(abs(seconds - 263) < 2)
    }

    @Test("a flat run is its own grade-adjusted pace")
    func flat() throws {
        let pace = try #require(GradeAdjustedPace(activity: run(seconds: 600, speed: 3, grade: { _ in 0 })))
        #expect(abs(try #require(pace.speed()) - 3) < 0.001)
        #expect(!pace.isHilly)
    }

    @Test("a stretch's pace weighs distance, not the average of its readings")
    func weighting() throws {
        // Flat for the first half, a 10 % climb for the second, at one speed throughout.
        let activity = run(seconds: 1200, speed: 3, grade: { $0 < 1800 ? 0 : 0.10 })
        let pace = try #require(GradeAdjustedPace(activity: activity))
        let whole = try #require(pace.speed())
        let first = try #require(pace.speed(from: 0, to: 590))
        let second = try #require(pace.speed(from: 620, to: 1200))
        #expect(abs(first - 3) < 0.05)
        #expect(second > 3 * 1.6)
        #expect(first < whole && whole < second)
        #expect(abs(pace.equivalentFlatMeters() - pace.equivalentFlatMeters(to: 600) - pace.equivalentFlatMeters(from: 600)) < 0.001)
    }

    @Test("hilly means at least 10 m climbed per kilometre")
    func hilly() throws {
        let steep = try #require(GradeAdjustedPace(activity: run(seconds: 600, speed: 3, grade: { _ in 0.05 })))
        #expect(steep.isHilly)
        let gentle = try #require(GradeAdjustedPace(activity: run(seconds: 600, speed: 3, grade: { _ in 0.005 })))
        #expect(!gentle.isHilly)
    }

    @Test("only runs have it, and only with altitude")
    func runsOnly() {
        #expect(GradeAdjustedPace(activity: run(seconds: 600, speed: 3, grade: { _ in 0.05 }, sport: .cycling)) == nil)
        #expect(GradeAdjustedPace(activity: run(seconds: 600, speed: 3, grade: { _ in 0.05 }, altitude: false)) == nil)
    }

    @Test("nothing covered gives no pace, and a pause isn't counted as time")
    func nothingCovered() throws {
        let pace = try #require(GradeAdjustedPace(activity: run(seconds: 600, speed: 3, grade: { _ in 0 })))
        #expect(pace.speed(from: 5000, to: 6000) == nil)
        #expect(pace.movingSeconds(from: 0, to: 100) == 100)
    }

    @Test("another model changes the result")
    func customModel() throws {
        struct Double2: GradeCostModel { func costFactor(atGrade grade: Double) -> Double { 2 } }
        let activity = run(seconds: 600, speed: 3, grade: { _ in 0.05 })
        let pace = try #require(GradeAdjustedPace(activity: activity, model: Double2()))
        #expect(abs(try #require(pace.speed()) - 6) < 0.001)
    }
}

@Suite("Grade-adjusted pace range queries (IOS-190)")
struct GradeAdjustedPaceRangeTests {
    /// A rolling run of an hour with a three-minute pause in the middle, so the pieces differ in factor and a gap is cut out.
    private func rolling() throws -> GradeAdjustedPace {
        var activity = run(seconds: 3600, speed: 3, grade: { 0.08 * sin($0 / 400) })
        activity.speed.removeAll { (900.0..<1080.0).contains($0.time.timeIntervalSince(start)) }
        return try #require(GradeAdjustedPace(activity: activity))
    }

    @Test("a range is the sum of the ranges that make it up, whatever the cuts")
    func additive() throws {
        let pace = try rolling()
        var seed: UInt64 = 42
        func next() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53) * 4000 - 200   // before the start and past the end too
        }
        for _ in 0..<500 {
            let (a, b, c) = { let v = [next(), next(), next()].sorted(); return (v[0], v[1], v[2]) }()
            let whole = pace.equivalentFlatMeters(from: a, to: c)
            let parts = pace.equivalentFlatMeters(from: a, to: b) + pace.equivalentFlatMeters(from: b, to: c)
            #expect(abs(whole - parts) < 1e-6)
            let seconds = pace.movingSeconds(from: a, to: c)
            #expect(abs(seconds - (pace.movingSeconds(from: a, to: b) + pace.movingSeconds(from: b, to: c))) < 1e-6)
        }
    }

    @Test("the seconds are the time inside the range less the pause, and none outside the run")
    func seconds() throws {
        let pace = try rolling()
        #expect(abs(pace.movingSeconds(from: 100, to: 700) - 600) < 1e-9)
        // 600 s to 1,200 s holds the 180 s with no readings (a gap of 185 s between the readings at 895 and 1,080).
        #expect(abs(pace.movingSeconds(from: 600, to: 1200) - (600 - 185)) < 1e-9)
        #expect(pace.movingSeconds(from: 950, to: 1050) == 0)
        #expect(pace.movingSeconds(from: -500, to: -1) == 0)
        #expect(pace.movingSeconds(from: 4000, to: 5000) == 0)
        #expect(abs(pace.movingSeconds() - (3600 - 185)) < 1e-9)
        // A range inside one piece, between two readings.
        #expect(abs(pace.movingSeconds(from: 101, to: 103) - 2) < 1e-9)
        #expect(pace.movingSeconds(from: 103, to: 103) == 0)
    }

    @Test("the whole run is the same as a range past both ends")
    func whole() throws {
        let pace = try rolling()
        #expect(abs(pace.equivalentFlatMeters() - pace.equivalentFlatMeters(from: -10, to: 99_999)) < 1e-9)
        #expect(pace.speed(from: 1000, to: 1050) == nil)
    }
}

@Suite("Grade-adjusted pace cost factor (IOS-182)")
struct GradeAdjustedPaceCostFactorTests {
    @Test("on a steady climb the average cost factor is the model's factor for that grade, over any stretch")
    func steady() throws {
        let pace = try #require(GradeAdjustedPace(activity: run(seconds: 1200, speed: 3, grade: { _ in 0.06 })))
        let expected = StandardGradeCostModel().costFactor(atGrade: 0.06)
        for (from, to) in [(100.0, 900.0), (0.0, .infinity), (333.0, 337.0)] {
            let factor = try #require(pace.averageCostFactor(from: from, to: to))
            #expect(abs(factor - expected) < 0.01)
        }
    }

    @Test("it is the flat distance over the distance run, and nil where nothing was covered")
    func ratio() throws {
        let pace = try #require(GradeAdjustedPace(activity: run(seconds: 1200, speed: 3, grade: { $0 < 1800 ? 0.0 : 0.1 })))
        let factor = try #require(pace.averageCostFactor(from: 0, to: 600))
        #expect(abs(factor - 1) < 0.01)
        #expect(abs(pace.equivalentFlatMeters(from: 0, to: 1200) / (3 * 1200) - (pace.averageCostFactor() ?? 0)) < 1e-9)
        #expect(pace.averageCostFactor(from: 5000, to: 6000) == nil)
        #expect(pace.averageCostFactor(from: 300, to: 300) == nil)
    }
}
