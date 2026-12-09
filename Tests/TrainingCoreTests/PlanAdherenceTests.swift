import Foundation
import Testing
@testable import TrainingCore

/// Scoring an activity against its planned workout (IOS-125).
@Suite("PlanAdherence")
struct PlanAdherenceTests {
    private let base = Date(timeIntervalSince1970: 1_699_920_000)
    private let athlete = AthleteProfile(
        sex: .male, paceModel: PaceModel(thresholdPaceSecondsPerKilometer: 300), timeZone: TimeZone(identifier: "UTC")!,
        heartRateZoneHistory: [HeartRateZoneSettings(effectiveDate: .distantPast, restingHeartRateBPM: 50, maxHeartRateBPM: 190)]
    )
    private var zones: HeartRateZoneModel { HeartRateZoneModel(settings: athlete.heartRateZoneHistory[0]) }

    private func at(_ seconds: Double) -> Date { base.addingTimeInterval(seconds) }

    /// One main step of `seconds` with `target`, as a one-block workout with a 60 s warm-up before it.
    private func workout(main seconds: Double, target: IntensityTarget?, goal: StepGoal? = nil) -> StructuredWorkout {
        StructuredWorkout(name: "t", sport: .running, blocks: [
            WorkoutBlock(steps: [WorkoutStep(kind: .warmup, goal: .time(60))]),
            WorkoutBlock(steps: [WorkoutStep(kind: .work, goal: goal ?? .time(seconds), target: target)])
        ])
    }

    private func steps(warmup: Double = 60, main: Double, mainDistance: Double? = nil) -> [ActivityStep] {
        [
            ActivityStep(block: 0, repetition: 0, step: 0, start: at(0), end: at(warmup)),
            ActivityStep(block: 1, repetition: 0, step: 0, start: at(warmup), end: at(warmup + main), distanceMeters: mainDistance)
        ]
    }

    private func heartRate(_ bpmAt: (Double) -> Double, upTo seconds: Double) -> [HeartRateSample] {
        stride(from: 0.0, through: seconds, by: 5).map { HeartRateSample(time: at($0), bpm: bpmAt($0)) }
    }

    private func activity(steps: [ActivityStep], heartRate: [HeartRateSample] = [], speed: [SpeedSample] = []) -> Activity {
        let end = steps.map(\.end).max() ?? base
        return Activity(source: .manual, sport: .running, start: base, duration: end.timeIntervalSince(base), heartRate: heartRate, speed: speed, steps: steps)
    }

    @Test("a heart rate in the target the whole step is fully on target and completed")
    func fullyOnTarget() throws {
        let plan = workout(main: 300, target: .heartRateRange(150, 160))
        let result = try #require(PlanAdherenceCalculator.score(
            activity(steps: steps(main: 300), heartRate: heartRate({ _ in 155 }, upTo: 360)), against: plan, athlete: athlete
        ))
        #expect(result.completed == 1)
        let main = result.steps[1]
        #expect(main.onTarget == 1)
        #expect(abs(main.scoredSeconds - 300) < 1)
        // The warm-up has no target, so it is not judged.
        #expect(result.steps[0].onTarget == nil)
    }

    @Test("the start is ignored until the heart rate first reaches the target, for at most 30 s per zone")
    func heartRateGrace() throws {
        let target = try #require(zones.zoneBPMRange(4))
        let low = try #require(zones.zoneBPMRange(1)).lowerBound + 1 // zone 1, three zones below
        let inside = (target.lowerBound + target.upperBound) / 2
        let plan = workout(main: 300, target: .heartRateRange(target.lowerBound, target.upperBound))

        // Climbs into the target 40 s after the step starts: those 40 s are ignored, the rest is on target.
        let quick = activity(steps: steps(main: 300), heartRate: heartRate({ $0 < 100 ? low : inside }, upTo: 360))
        let early = try #require(PlanAdherenceCalculator.score(quick, against: plan, athlete: athlete)).steps[1]
        #expect(early.onTarget == 1)
        #expect(abs(early.scoredSeconds - 260) < 6)

        // Never reaches it: only the grace (3 zones = 90 s) is ignored, the rest is off target.
        let never = activity(steps: steps(main: 300), heartRate: heartRate({ _ in low }, upTo: 360))
        let late = try #require(PlanAdherenceCalculator.score(never, against: plan, athlete: athlete)).steps[1]
        #expect(late.onTarget == 0)
        #expect(abs(late.scoredSeconds - 210) < 6)
    }

    @Test("the heart-rate grace never exceeds two minutes")
    func graceCap() throws {
        let target = try #require(zones.zoneBPMRange(5))
        let plan = workout(main: 300, target: .heartRateRange(target.lowerBound, target.upperBound))
        // Zone 0 to zone 5 would be 150 s; only 120 s are ignored.
        let result = try #require(PlanAdherenceCalculator.score(
            activity(steps: steps(main: 300), heartRate: heartRate({ _ in 60 }, upTo: 360)), against: plan, athlete: athlete
        )).steps[1]
        #expect(abs(result.scoredSeconds - 180) < 6)
    }

    @Test("a pace step ignores its first 10 s and is judged on a 10 s rolling average")
    func paceRolling() throws {
        // 5:00 per km is 3.333 m/s; the target is 4:50 to 5:10.
        let plan = workout(main: 120, target: .pace(290...310))
        // On target except a single noisy second at 100 s, which the average smooths over.
        let speed = stride(from: 0.0, through: 180, by: 1).map {
            SpeedSample(time: at($0), metersPerSecond: $0 == 100 ? 8 : 3.333)
        }
        let result = try #require(PlanAdherenceCalculator.score(
            activity(steps: steps(main: 120), speed: speed), against: plan, athlete: athlete
        )).steps[1]
        #expect(abs(result.scoredSeconds - 110) < 2)
        #expect((result.onTarget ?? 0) > 0.85)
        #expect((result.onTarget ?? 1) < 1)

        // Far too slow throughout: judged and off target.
        let slow = (0...180).map { SpeedSample(time: at(Double($0)), metersPerSecond: 2) }
        let off = try #require(PlanAdherenceCalculator.score(
            activity(steps: steps(main: 120), speed: slow), against: plan, athlete: athlete
        )).steps[1]
        #expect(off.onTarget == 0)
    }

    @Test("a skipped step lowers completed only, and time after the plan is not judged")
    func skippedAndAfterPlan() throws {
        let plan = StructuredWorkout(name: "t", sport: .running, blocks: [
            WorkoutBlock(steps: [WorkoutStep(kind: .warmup, goal: .time(60))]),
            WorkoutBlock(steps: [WorkoutStep(kind: .work, goal: .time(300), target: .heartRateRange(150, 160))]),
            WorkoutBlock(steps: [WorkoutStep(kind: .cooldown, goal: .time(60))])
        ])
        // The cool-down was skipped; the athlete kept jogging at 100 bpm after the main step.
        let recorded = steps(main: 300)
        let result = try #require(PlanAdherenceCalculator.score(
            activity(steps: recorded, heartRate: heartRate({ $0 < 360 ? 155 : 100 }, upTo: 600)), against: plan, athlete: athlete
        ))
        #expect(result.steps[2].recorded == nil)
        #expect(result.steps[2].completed == 0)
        #expect(result.onTarget == 1)
        // 360 of 420 planned seconds were done.
        #expect(abs(result.completed - 360.0 / 420.0) < 0.001)
    }

    @Test("a step cut short is partly completed; a distance step is completed by distance")
    func partial() throws {
        let timed = try #require(PlanAdherenceCalculator.score(
            activity(steps: steps(main: 150), heartRate: []), against: workout(main: 300, target: nil), athlete: athlete
        ))
        #expect(abs(timed.steps[1].completed - 0.5) < 0.001)

        let distance = try #require(PlanAdherenceCalculator.score(
            activity(steps: steps(main: 200, mainDistance: 800)), against: workout(main: 0, target: nil, goal: .distance(1000)), athlete: athlete
        ))
        #expect(abs(distance.steps[1].completed - 0.8) < 0.001)
    }

    @Test("without recorded steps, or ones that do not fit the plan, there is no score")
    func noAlignment() {
        let plan = workout(main: 300, target: nil)
        #expect(PlanAdherenceCalculator.score(activity(steps: []), against: plan, athlete: athlete) == nil)
    }

    @Test("a power or effort target is not judged, and neither is time with no readings")
    func notJudged() throws {
        let power = try #require(PlanAdherenceCalculator.score(
            activity(steps: steps(main: 300), heartRate: heartRate({ _ in 155 }, upTo: 360)),
            against: workout(main: 300, target: .power(200...250)), athlete: athlete
        ))
        #expect(power.steps[1].onTarget == nil && power.onTarget == nil)

        // Readings for only the first 60 s of a 300 s step: the other 240 s have none and are not judged.
        let sparse = try #require(PlanAdherenceCalculator.score(
            activity(steps: steps(main: 300), heartRate: heartRate({ _ in 155 }, upTo: 120)),
            against: workout(main: 300, target: .heartRateRange(150, 160)), athlete: athlete
        )).steps[1]
        #expect(sparse.scoredSeconds < 100)
        #expect(sparse.onTarget == 1)
    }

    // MARK: Repeats, zone targets, edge cases

    @Test("a repeated block is scored once per repetition, in order")
    func repeats() throws {
        let plan = StructuredWorkout(name: "t", sport: .running, blocks: [
            WorkoutBlock(steps: [WorkoutStep(kind: .work, goal: .time(60), target: .heartRateRange(150, 160))], repetitions: 3)
        ])
        // Two repetitions were done, the third was skipped; the second was too high (a zone above, so its start is ignored for 30 s).
        let recorded = [
            ActivityStep(block: 0, repetition: 0, step: 0, start: at(0), end: at(60)),
            ActivityStep(block: 0, repetition: 1, step: 0, start: at(60), end: at(120))
        ]
        let result = try #require(PlanAdherenceCalculator.score(
            activity(steps: recorded, heartRate: heartRate({ $0 < 60 ? 155 : 165 }, upTo: 120)), against: plan, athlete: athlete
        ))
        #expect(result.steps.map(\.repetition) == [1, 2, 3])
        #expect(result.steps[0].onTarget == 1)
        #expect(result.steps[1].onTarget == 0)
        #expect(result.steps[2].judgement == .skipped)
        #expect(abs(result.completed - 2.0 / 3.0) < 0.001)
        // Skipped steps do not lower on target: 60 s in target and 30 s judged out of it.
        #expect(abs((result.onTarget ?? 0) - 60.0 / 90.0) < 0.05)
    }

    @Test("a zone target is turned into bpm with the zone settings of the activity's day")
    func zoneTarget() throws {
        let zone3 = try #require(zones.zoneBPMRange(3))
        let inside = (zone3.lowerBound + zone3.upperBound) / 2
        let plan = workout(main: 300, target: .heartRateZone(3))
        let result = try #require(PlanAdherenceCalculator.score(
            activity(steps: steps(main: 300), heartRate: heartRate({ _ in inside }, upTo: 360)), against: plan, athlete: athlete
        )).steps[1]
        #expect(result.judgement == .judged)
        #expect(result.onTarget == 1)

        // An athlete with no zone settings at all: the zone cannot be turned into bpm.
        let none = AthleteProfile(
            sex: .male, paceModel: PaceModel(thresholdPaceSecondsPerKilometer: 300), timeZone: TimeZone(identifier: "UTC")!,
            heartRateZoneHistory: []
        )
        let unresolved = try #require(PlanAdherenceCalculator.score(
            activity(steps: steps(main: 300), heartRate: heartRate({ _ in inside }, upTo: 360)), against: plan, athlete: none
        )).steps[1]
        #expect(unresolved.judgement == .unresolvedTarget)
        #expect(unresolved.onTarget == nil)
    }

    @Test("with the heart rate at the start unknown, the full two minutes are ignored")
    func unknownStartHeartRate() throws {
        let plan = workout(main: 300, target: .heartRateRange(150, 160))
        // The first reading is 100 s into the step, beyond the 30 s a reading is held: nothing at the start.
        let samples = stride(from: 160.0, through: 360, by: 5).map { HeartRateSample(time: at($0), bpm: 120) }
        let result = try #require(PlanAdherenceCalculator.score(
            activity(steps: steps(main: 300), heartRate: samples), against: plan, athlete: athlete
        )).steps[1]
        #expect(abs(result.scoredSeconds - 180) < 6)
    }

    @Test("a gap in the readings longer than 30 s is not judged, in or out of the target")
    func readingGap() throws {
        let plan = workout(main: 300, target: .heartRateRange(150, 160))
        let samples = [HeartRateSample(time: at(60), bpm: 155), HeartRateSample(time: at(200), bpm: 155)]
        let result = try #require(PlanAdherenceCalculator.score(
            activity(steps: steps(main: 300), heartRate: samples), against: plan, athlete: athlete
        )).steps[1]
        // 30 s after the first reading and 30 s after the second (the last is held to the end of the step at most 30 s).
        #expect(abs(result.scoredSeconds - 60) < 1)
        #expect(result.onTarget == 1)
    }

    @Test("heart rate noise around the target is scored by the time in it, the same for a seeded run each time")
    func noisy() throws {
        var generator = SeededGenerator(seed: 42)
        let samples = stride(from: 0.0, through: 360, by: 1).map {
            HeartRateSample(time: at($0), bpm: 155 + Double.random(in: -8...8, using: &generator))
        }
        let plan = workout(main: 300, target: .heartRateRange(150, 160))
        let result = try #require(PlanAdherenceCalculator.score(activity(steps: steps(main: 300), heartRate: samples), against: plan, athlete: athlete))
        // Uniform noise of ±8 around 155 is inside 150...160 for 10 of its 16 bpm.
        let share = try #require(result.steps[1].onTarget)
        #expect(abs(share - 10.0 / 16.0) < 0.1)
    }

    @Test("a stop is not judged on pace, and a distance step with no recorded distance is completed by time")
    func stopAndDistance() throws {
        let plan = workout(main: 0, target: .pace(290...310), goal: .distance(1000))
        // Stopped until 150 s, then running; the step is 60...180 s.
        let speed = (0...180).map { SpeedSample(time: at(Double($0)), metersPerSecond: $0 < 150 ? 0 : 3.333) }
        let result = try #require(PlanAdherenceCalculator.score(
            activity(steps: steps(main: 120), speed: speed), against: plan, athlete: athlete
        )).steps[1]
        #expect(result.judgement == .judged)
        #expect(result.scoredSeconds > 20 && result.scoredSeconds < 40)
        #expect(result.completed > 0 && result.completed <= 1)

        let stopped = (0...180).map { SpeedSample(time: at(Double($0)), metersPerSecond: 0) }
        let none = try #require(PlanAdherenceCalculator.score(
            activity(steps: steps(main: 120), speed: stopped), against: plan, athlete: athlete
        )).steps[1]
        #expect(none.judgement == .noReadings)
    }

    @Test("an open step is weighted by how long it was recorded, and each step says why it was or was not judged")
    func judgements() throws {
        let plan = StructuredWorkout(name: "t", sport: .running, blocks: [
            WorkoutBlock(steps: [WorkoutStep(kind: .warmup, goal: .open)]),
            WorkoutBlock(steps: [WorkoutStep(kind: .work, goal: .time(60), target: .rpe(7))])
        ])
        let result = try #require(PlanAdherenceCalculator.score(
            activity(steps: steps(warmup: 120, main: 60)), against: plan, athlete: athlete
        ))
        #expect(result.steps[0].plannedSeconds == 120)
        #expect(result.steps[0].judgement == .notTargeted)
        #expect(result.steps[1].judgement == .notTargeted)
        #expect(result.completed == 1)
    }
}
