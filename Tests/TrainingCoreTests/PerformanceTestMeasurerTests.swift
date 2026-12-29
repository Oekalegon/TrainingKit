import Foundation
import Testing
@testable import TrainingCore

@Suite("PerformanceTestMeasurer")
struct PerformanceTestMeasurerTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)
    private let measurer = PerformanceTestMeasurer()

    private func at(_ second: Double) -> Date { start.addingTimeInterval(second) }

    private func step(_ block: Int, _ from: Double, _ to: Double, meters: Double? = nil) -> ActivityStep {
        ActivityStep(
            block: block, repetition: 0, step: 0, start: at(from), end: at(to), distanceMeters: meters)
    }

    private func activity(
        duration: Double, steps: [ActivityStep] = [], speed: (Double) -> Double = { _ in 3 },
        heartRate: (Double) -> Double = { _ in 150 }
    ) -> Activity {
        let seconds = stride(from: 0.0, through: duration, by: 5)
        return Activity(
            source: .healthKit(UUID()), sport: .running, start: start, duration: duration,
            heartRate: seconds.map { HeartRateSample(time: at($0), bpm: heartRate($0)) },
            speed: seconds.map { SpeedSample(time: at($0), metersPerSecond: speed($0)) }, steps: steps
        )
    }

    @Test("a climb is the time between the two lap presses")
    func climb() throws {
        let workout = try BuiltInWorkoutTemplates.climbTimeTrial.instantiate()
        let run = activity(
            duration: 2400, steps: [step(0, 0, 600), step(1, 600, 1500, meters: 1800), step(2, 1500, 2400)],
            heartRate: { (600...1500).contains($0) ? 170 : 130 })

        let result = try #require(try measurer.measure(run, workout: workout))

        #expect(result.seconds == 900)
        #expect(result.distanceMeters == 1800)
        #expect(result.averageHeartRateBPM == 170)
        #expect(!result.isEstimated)
    }

    @Test("a climb without recorded laps can't be measured")
    func climbWithoutSteps() throws {
        let workout = try BuiltInWorkoutTemplates.climbTimeTrial.instantiate()
        #expect(throws: FieldTestError.effortNotLocated) {
            try measurer.measure(activity(duration: 2400), workout: workout)
        }
    }

    @Test("a 3 km time trial is the time of its distance step")
    func timeTrial() throws {
        let workout = try BuiltInWorkoutTemplates.timeTrial3K.instantiate()
        let run = activity(
            duration: 2220, steps: [step(0, 0, 900), step(1, 900, 1620, meters: 3000), step(2, 1620, 2220)])

        let result = try #require(try measurer.measure(run, workout: workout))

        #expect(result.seconds == 720)
        #expect(result.secondsPerKilometer == 240)
    }

    @Test("a time trial stopped early is refused")
    func timeTrialShort() throws {
        let workout = try BuiltInWorkoutTemplates.timeTrial5K.instantiate()
        let run = activity(
            duration: 2220, steps: [step(0, 0, 900), step(1, 900, 1620, meters: 3200), step(2, 1620, 2220)])

        #expect(throws: FieldTestError.distanceTooShort(recordedMeters: 3200)) {
            try measurer.measure(run, workout: workout)
        }
    }

    @Test("without steps a time trial is the fastest stretch of its distance, marked as estimated")
    func timeTrialFromSpeed() throws {
        let workout = try BuiltInWorkoutTemplates.timeTrial3K.instantiate()
        let run = activity(duration: 2400, speed: { (900...1900).contains($0) ? 4 : 2 })

        let result = try #require(try measurer.measure(run, workout: workout))

        #expect(abs(result.seconds - 750) < 3)
        #expect(result.isEstimated)
    }

    @Test("drift is the speed per heartbeat lost from the first half to the second")
    func drift() throws {
        let workout = try BuiltInWorkoutTemplates.driftRun.instantiate()
        let run = activity(
            duration: 4500, steps: [step(0, 0, 900), step(1, 900, 4500)],
            heartRate: { $0 <= 2700 ? 140 : 147 })

        let result = try #require(try measurer.measure(run, workout: workout))

        let drift = try #require(result.driftPercent)
        let expected: Double = (1.0 - 140.0 / 147.0) * 100.0
        #expect((drift - expected).magnitude < 0.2)
        #expect(!result.isGradeAdjusted)
    }

    @Test("a drift run without speed is refused")
    func driftWithoutSpeed() throws {
        let workout = try BuiltInWorkoutTemplates.driftRun.instantiate()
        let run = activity(duration: 4500, steps: [step(0, 0, 900), step(1, 900, 4500)], speed: { _ in 0 })

        #expect(throws: FieldTestError.insufficientSpeed) { try measurer.measure(run, workout: workout) }
    }

    @Test("the 30-minute test gets the pace of the whole effort and the heart rate of its last 20 minutes")
    func threshold() throws {
        let workout = try BuiltInWorkoutTemplates.lthrTest.instantiate()
        let run = activity(
            duration: 3000,
            steps: [step(0, 0, 600), step(1, 600, 900), step(2, 900, 2700), step(3, 2700, 3000)],
            heartRate: { $0 < 1500 ? 160 : 170 })

        let result = try #require(try measurer.measure(run, workout: workout))

        #expect(result.seconds == 1800)
        #expect(abs(try #require(result.distanceMeters) - 5400) < 1)
        #expect(result.averageHeartRateBPM == 170)
    }

    @Test("an ordinary workout and a max heart rate test have no performance result")
    func notATest() throws {
        let workout = try BuiltInWorkoutTemplates.maxHRTest.instantiate()
        #expect(try measurer.measure(activity(duration: 600), workout: workout) == nil)
    }

    @Test("a run tagged snow says so")
    func snowTag() throws {
        let workout = try BuiltInWorkoutTemplates.timeTrial3K.instantiate()
        let tags = [try #require(ActivityTag("Snow"))]
        let result = try #require(
            try measurer.measure(activity(duration: 2400), workout: workout, tags: tags))
        #expect(result.isSnowTagged)
    }

    @Test("a plan-timed 30-minute test that ends in a cooldown is refused, as its heart-rate result is")
    func thresholdCooldownInWindow() throws {
        let workout = try BuiltInWorkoutTemplates.lthrTest.instantiate()
        let run = activity(duration: 3000, heartRate: { $0 < 2500 ? 170 : 120 })

        #expect(throws: FieldTestError.effortNotLocated) { try measurer.measure(run, workout: workout) }
    }

    @Test("a GPS spike doesn't make a time trial faster")
    func spikeIgnored() throws {
        let workout = try BuiltInWorkoutTemplates.timeTrial3K.instantiate()
        let run = activity(duration: 2400, speed: { $0 == 1200 ? 60 : 3 })

        let result = try #require(try measurer.measure(run, workout: workout))

        #expect(abs(result.seconds - 1000) < 1)
    }

    @Test("the model measures the test its activity is linked to")
    @MainActor
    func throughTheModel() async throws {
        let store = InMemoryStore()
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store,
            cycleStore: store, raceStore: store, athleteStore: store
        )
        let model = TrainingModel(stores: stores, athlete: .fixture(maxHeartRateBPM: 178))
        let workout = try BuiltInWorkoutTemplates.timeTrial3K.instantiate()
        let plan = PlannedActivity(workoutID: workout.id, date: start)
        try await model.add(workout)
        try await model.add(plan)
        var run = activity(duration: 2400)
        run.linkedPlanID = plan.id
        try await store.upsert([run])

        let result = try await model.performanceTestResult(forActivity: run.id)

        #expect(result?.purpose == .timeTrial3K)
    }
}
