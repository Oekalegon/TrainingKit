import Foundation
import Testing
@testable import TrainingCore

@Suite("CourseEstimate (APP-35)")
struct CourseEstimateTests {
    private let calculator = StatisticsCalculator()
    private static func athlete(zones: Bool = true) -> AthleteProfile {
        AthleteProfile(
            sex: .male, paceModel: PaceModel(thresholdPaceSecondsPerKilometer: 300), timeZone: TimeZone(identifier: "UTC")!,
            heartRateZoneHistory: zones
                ? [HeartRateZoneSettings(effectiveDate: .distantPast, restingHeartRateBPM: 50, maxHeartRateBPM: 190)] : []
        )
    }

    private let athlete = Self.athlete()

    /// A straight course of `meters` due north, climbing `grade` all the way.
    private func course(meters: Double, grade: Double = 0) -> Course {
        let count = Int(meters / 100) + 1
        let points = (0..<count).map { index in
            let along = meters * Double(index) / Double(count - 1)
            return CoursePoint(latitude: 60 + along / 111_195, longitude: 10, altitude: 100 + along * grade)
        }
        return Course(name: "Course", points: points, source: .drawn)
    }

    private func workout(_ goals: [StepGoal], sport: Sport = .running) -> StructuredWorkout {
        StructuredWorkout(
            name: "Run", sport: sport,
            blocks: [WorkoutBlock(steps: goals.map { WorkoutStep(kind: .work, goal: $0, target: .heartRateZone(2)) })]
        )
    }

    private func estimate(
        _ workout: StructuredWorkout, on course: Course, isMinimum: Bool = false
    ) -> CourseEstimate? {
        calculator.courseEstimate(for: workout, on: course, athlete: athlete, courseIsMinimum: isMinimum)
    }

    @Test("on flat ground a course as long as the steps changes nothing")
    func flatFit() throws {
        let run = workout([.distance(5000)])
        let result = try #require(estimate(run, on: course(meters: 5000)))
        let flat = calculator.projection(for: run, athlete: athlete)
        #expect(abs(result.distanceMeters - 5000) < 20)
        #expect(abs(result.duration - flat.duration) < 5)
        #expect(result.steps.map(\.reached) == [1])
        #expect(result.extraMeters < 20)
        #expect(!result.differsNotably)
    }

    @Test("a climb makes a distance step slower, and a timed one shorter")
    func climb() throws {
        let hill = course(meters: 5000, grade: 0.1)
        let flat = course(meters: 5000)
        let byDistance = workout([.distance(5000)])
        let slower = try #require(estimate(byDistance, on: hill))
        let level = try #require(estimate(byDistance, on: flat))
        #expect(slower.duration > level.duration * 1.3)

        // Half an hour doesn't get as far uphill, so less of the course is the steps' and more is left over.
        let byTime = workout([.time(1800)])
        let uphill = try #require(estimate(byTime, on: course(meters: 20_000, grade: 0.1)))
        let onFlat = try #require(estimate(byTime, on: course(meters: 20_000)))
        #expect(uphill.steps[0].distanceMeters < onFlat.steps[0].distanceMeters * 0.8)
        #expect(uphill.extraMeters > onFlat.extraMeters)
    }

    @Test("a shorter course leaves the later steps partly or not at all reached")
    func shorterCourse() throws {
        let result = try #require(estimate(
            workout([.distance(2000), .distance(2000), .distance(2000)]), on: course(meters: 3000)
        ))
        #expect(result.steps[0].reached == 1)
        #expect(abs(result.steps[1].reached - 0.5) < 0.01)
        #expect(result.steps[2].reached == 0)
        #expect(abs(result.distanceMeters - 3000) < 5)
        #expect(result.workout.blocks[0].steps.count == 2)
        #expect(result.differsNotably)
    }

    @Test("a longer course adds the rest at easy pace")
    func longerCourse() throws {
        let run = workout([.distance(5000)])
        let result = try #require(estimate(run, on: course(meters: 8000)))
        #expect(abs(result.extraMeters - 3000) < 10)
        #expect(result.extraDuration > 0)
        #expect(abs(result.distanceMeters - 8000) < 10)
        #expect(result.workout.blocks[0].steps.count == 2)
        #expect(result.workout.id == run.id)
        #expect(result.differsNotably)
    }

    @Test("a course that is a minimum never makes the workout shorter")
    func minimum() throws {
        let run = workout([.distance(2000), .distance(2000)])
        let result = try #require(estimate(run, on: course(meters: 1000), isMinimum: true))
        #expect(abs(result.distanceMeters - 4000) < 10)
        #expect(result.duration >= calculator.projection(for: run, athlete: athlete).duration - 5)
        #expect(result.workout.blocks[0].steps.count == 2)
    }

    @Test("a course without heights counts as flat")
    func noHeights() throws {
        var bare = course(meters: 5000, grade: 0.1)
        bare.points = bare.points.map { CoursePoint(latitude: $0.latitude, longitude: $0.longitude) }
        let run = workout([.distance(5000)])
        let result = try #require(estimate(run, on: bare))
        #expect(abs(result.duration - calculator.projection(for: run, athlete: athlete).duration) < 5)
    }

    @Test("repetitions are expanded, each step keeping its place")
    func repetitions() throws {
        let run = StructuredWorkout(name: "Reps", sport: .running, blocks: [
            WorkoutBlock(steps: [
                WorkoutStep(kind: .work, goal: .distance(400), target: .heartRateZone(4)),
                WorkoutStep(kind: .recovery, goal: .time(60), target: .heartRateZone(1)),
            ], repetitions: 2),
        ])
        let result = try #require(estimate(run, on: course(meters: 5000)))
        #expect(result.steps.map(\.repetition) == [1, 1, 2, 2])
        #expect(result.steps.map(\.index) == [0, 1, 0, 1])
    }

    @Test("no estimate for another sport, an empty course or no zones")
    func none() {
        let run = workout([.distance(5000)])
        #expect(estimate(workout([.time(600)], sport: .cycling), on: course(meters: 5000)) == nil)
        #expect(estimate(run, on: Course(name: "Empty", points: [], source: .drawn)) == nil)
        #expect(calculator.courseEstimate(for: run, on: course(meters: 5000), athlete: Self.athlete(zones: false)) == nil)
    }

    @Test("the totals and the daily load count a plan on a course by what it comes to there")
    func totals() throws {
        let run = workout([.distance(5000)])
        let today = Date(timeIntervalSince1970: 1_800_000_000)
        let plan = PlannedActivity(workoutID: run.id, date: today.addingTimeInterval(86_400))
        let onCourse = try #require(estimate(run, on: course(meters: 10_000)))
        var withCourse = calculator
        withCourse.courseEstimates = [plan.id: onCourse]
        func stats(_ calculator: StatisticsCalculator) -> SportPeriodStats? {
            calculator.periodStats(
                activities: [], plans: [plan], workouts: [run], athlete: athlete,
                range: today...today.addingTimeInterval(3 * 86_400), asOf: today, previous: nil
            ).bySport[.running]
        }
        let flat = try #require(stats(calculator))
        let fitted = try #require(stats(withCourse))
        #expect(fitted.distanceMeters == onCourse.distanceMeters)
        #expect(fitted.time == onCourse.duration)
        #expect(fitted.load > flat.load * 1.5)

        func load(_ estimates: [UUID: CourseEstimate]) -> Double {
            DailyLoadSeries().days(
                activities: [], plans: [plan], workouts: [run], estimator: TRIMPPlanEstimator(), calculators: [],
                athlete: athlete, today: today, courseEstimates: estimates
            ).reduce(0) { $0 + $1.load }
        }
        #expect(load([plan.id: onCourse]) > load([:]) * 1.5)
    }

    @Test("the model's fitness series counts a plan on a course by its load there, and follows a change of course")
    @MainActor
    func series() async throws {
        let today = Date(timeIntervalSince1970: 1_700_000_000)
        let store = InMemoryStore()
        let model = TrainingModel(
            stores: StoreSet(
                activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store,
                athleteStore: store, courseStore: store),
            athlete: athlete)
        let short = try await model.save(course(meters: 1_000), asOf: today)
        let run = workout([.distance(5_000)])
        try await model.add(run, asOf: today)
        let plan = PlannedActivity(workoutID: run.id, date: today)
        try await model.add(plan, asOf: today)
        try await model.load(in: today.addingTimeInterval(-86_400)...today.addingTimeInterval(86_400), asOf: today)
        func load() -> Double { model.metrics.first { $0.isProjected && $0.load > 0 }?.load ?? 0 }
        let without = load()

        try await model.setCourse(short.id, forPlan: plan.id)
        await model.recompute(asOf: today)

        #expect(load() > 0)
        #expect(load() < without)

        try await model.setCourse(PlannedActivity.noCourseID, forPlan: plan.id)
        await model.recompute(asOf: today)

        #expect(load() == without)
    }
}
