import Foundation
import Testing
@testable import TrainingCore

/// A planned workout's expected time in zones from the athlete's earlier runs (TrainingApp IOS-173), through
/// ``PlannedIntensityClassifier/expectedTimeInZones(_:athlete:paceHistory:before:excluding:)``.
///
/// Karvonen zones from 50 to 190 bpm: zone 1 is 120–134 bpm, zone 2 134–148, zone 3 148–162, zone 4 162–176.
@Suite("Expected time in zones (IOS-173)")
struct ExpectedTimeInZonesTests {
    private let athlete = AthleteProfile.fixture(thresholdPaceSecondsPerKilometer: 300)
    private let classifier = PlannedIntensityClassifier()
    private let gap: TimeInterval = 30

    private func day(_ offset: Int) -> Date {
        Date(timeIntervalSince1970: 1_700_000_000 + Double(offset) * 86400)
    }

    /// Back-to-back phases of steady speed and heart rate, sampled every 5 s.
    private func activity(start: Date, linkedPlanID: UUID? = nil, phases: [(seconds: Double, bpm: Double)]) -> Activity {
        var speed: [SpeedSample] = []
        var heartRate: [HeartRateSample] = []
        var offset = 0.0
        for phase in phases {
            for t in stride(from: 0.0, to: phase.seconds, by: 5) {
                let time = start.addingTimeInterval(offset + t)
                speed.append(SpeedSample(time: time, metersPerSecond: 3))
                heartRate.append(HeartRateSample(time: time, bpm: phase.bpm))
            }
            offset += phase.seconds
        }
        let end = start.addingTimeInterval(offset)
        speed.append(SpeedSample(time: end, metersPerSecond: 3))
        heartRate.append(HeartRateSample(time: end, bpm: phases.last?.bpm ?? 0))
        return Activity(
            source: .healthKit(UUID()), sport: .running, start: start, duration: offset,
            distanceMeters: offset * 3, heartRate: heartRate, speed: speed, linkedPlanID: linkedPlanID)
    }

    private func step(_ kind: StepKind, _ seconds: TimeInterval, zone: Int?) -> WorkoutStep {
        WorkoutStep(kind: kind, goal: .time(seconds), target: zone.map { .heartRateZone($0) })
    }

    /// 10 min warm-up in zone 1, a 4 min rep in zone 4 and a 3 min recovery in zone 1.
    private let intervals = StructuredWorkout(name: "Rep", sport: .running, blocks: [
        WorkoutBlock(steps: [WorkoutStep(kind: .warmup, goal: .time(600), target: .heartRateZone(1))]),
        WorkoutBlock(steps: [
            WorkoutStep(kind: .work, goal: .time(240), target: .heartRateZone(4)),
            WorkoutStep(kind: .recovery, goal: .time(180), target: .heartRateZone(1)),
        ]),
    ])

    private func expected(
        _ workout: StructuredWorkout, history: PaceHistory = .empty, before cutoff: Date? = nil
    ) -> PlannedTimeInZones {
        classifier.expectedTimeInZones(workout, athlete: athlete, paceHistory: history, before: cutoff ?? day(30))
    }

    @Test("without history the steps decide, with heart rate passing through the zones between them")
    func planAlone() {
        let times = expected(intervals)
        // The rep rises from zone 1 through 2 and 3 (10 + 20 + 20 s); the recovery falls from 4 through 3 and 2 (20 + 40 + 40 s).
        #expect(times.zoneSeconds == [690, 60, 60, 210, 0])
        #expect(times.totalSeconds == 1020)
        #expect(times.activityCount == 0)
        #expect(!times.isForecast)
    }

    @Test("the passage takes half a zone in the zone before and a whole one in each between, slower down than up")
    func passage() {
        let up = PlannedIntensityClassifier.passage(from: 1, to: 4, stepSeconds: 600)
        #expect(up.map(\.zone) == [1, 2, 3])
        #expect(up.map(\.seconds) == [10, 20, 20])
        let down = PlannedIntensityClassifier.passage(from: 4, to: 1, stepSeconds: 600)
        #expect(down.map(\.zone) == [4, 3, 2])
        #expect(down.map(\.seconds) == [20, 40, 40])
        #expect(PlannedIntensityClassifier.passage(from: 3, to: 3, stepSeconds: 600).isEmpty)
        let short = PlannedIntensityClassifier.passage(from: 1, to: 5, stepSeconds: 40)
        #expect(abs(short.reduce(0) { $0 + $1.seconds } - 30) < 1e-9)
    }

    @Test("a recovery run spends the time in zone 2 that similar earlier runs did")
    func similarRunsMix() {
        let recovery = StructuredWorkout(name: "Recovery", sport: .running, blocks: [
            WorkoutBlock(steps: [step(.work, 2400, zone: 1)]),
        ])
        // Earlier runs, not linked to a plan: two thirds in zone 1, a third in zone 2.
        let runs = (1...3).map { activity(start: day($0), phases: [(1600, 128), (800, 140)]) }
        let history = PaceHistory(activities: runs, plans: [], workouts: [], athlete: athlete, gapThresholdSeconds: gap)

        let times = expected(recovery, history: history)
        #expect(times.activityCount == 3)
        #expect(times.seconds(inZone: 2) > 300)
        #expect(times.seconds(inZone: 2) < 800)
        #expect(abs(times.totalSeconds - 2400) < 1e-6)
    }

    @Test("a recovery after a rep takes where the heart rate was in earlier recoveries after a rep")
    func linkedSteps() {
        let plan = PlannedActivity(workoutID: intervals.id, date: day(2))
        // The recovery was run in zone 3 the whole time: the heart rate stayed up after the rep.
        let run = activity(start: day(2), linkedPlanID: plan.id, phases: [(600, 128), (240, 170), (180, 155)])
        let history = PaceHistory(activities: [run], plans: [plan], workouts: [intervals], athlete: athlete, gapThresholdSeconds: gap)

        let observed = history.observations.first?.steps.last
        #expect(observed?.previousZone == 4)
        #expect((observed?.zoneSeconds[3] ?? 0) > 170)

        let planAlone = expected(intervals)
        let learned = expected(intervals, history: history)
        #expect(learned.activityCount == 1)
        #expect(learned.seconds(inZone: 3) > planAlone.seconds(inZone: 3) + 60)
        #expect(abs(learned.totalSeconds - planAlone.totalSeconds) < 1e-6)
    }

    @Test("runs on or after the cutoff, or left out, don't count")
    func cutoffAndExclusion() {
        let run = activity(start: day(5), phases: [(1600, 128), (800, 140)])
        let history = PaceHistory(activities: [run], plans: [], workouts: [], athlete: athlete, gapThresholdSeconds: gap)
        let recovery = StructuredWorkout(name: "Recovery", sport: .running, blocks: [WorkoutBlock(steps: [step(.work, 2400, zone: 1)])])

        #expect(expected(recovery, history: history, before: day(5)).zoneSeconds == [2400, 0, 0, 0, 0])
        let excluded = classifier.expectedTimeInZones(
            recovery, athlete: athlete, paceHistory: history, before: day(30), excluding: run.id)
        #expect(excluded.activityCount == 0)
    }

    @Test("a step without a target counts apart and breaks the passage")
    func noTarget() {
        let workout = StructuredWorkout(name: "Mixed", sport: .running, blocks: [
            WorkoutBlock(steps: [step(.work, 300, zone: 1), step(.work, 300, zone: nil), step(.work, 300, zone: 4)]),
        ])
        let times = expected(workout)
        #expect(times.zoneSeconds == [300, 0, 0, 300, 0])
        #expect(times.noTargetSeconds == 300)
    }
}
