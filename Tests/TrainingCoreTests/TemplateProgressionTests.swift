import Foundation
import Testing
@testable import TrainingCore

@Suite("TemplateProgression")
struct TemplateProgressionTests {
    private let athlete = AthleteProfile.fixture()
    private let day: TimeInterval = 86_400
    private let origin = Date(timeIntervalSince1970: 1_700_000_000)
    private let template = WorkoutTemplate(
        name: "Tempo",
        sport: .running,
        parameters: [WorkoutTemplateParameter(key: "duration", name: "Duration", unit: .minutes, defaultValue: 40 * 60)],
        blocks: [TemplateBlock(steps: [TemplateStep(kind: .work, goal: .time(.parameter("duration")), target: .heartRateZone(3))])]
    )

    private func workout(minutes: Double) throws -> StructuredWorkout {
        try template.instantiate(values: ["duration": minutes * 60])
    }

    /// A completed activity `days` after the origin: a climb at `speed` m/s, with `watts` when given.
    private func activity(days: Double, speed: Double = 3, watts: Double? = nil, altitude: Bool = true) -> Activity {
        let start = origin.addingTimeInterval(days * day)
        let times = stride(from: 0, through: 600, by: 5).map { start.addingTimeInterval(Double($0)) }
        var activity = Activity(
            source: .manual, sport: .running, start: start, duration: 600,
            speed: times.map { SpeedSample(time: $0, metersPerSecond: speed) })
        if altitude {
            activity.elevationSamples = times.enumerated().map { ElevationSample(time: $1, meters: 100 + Double($0) * 0.3 * speed * 5 / 10) }
        }
        if let watts { activity.powerSamples = times.map { PowerSample(time: $0, watts: watts) } }
        return activity
    }

    private func progression(
        reference: StructuredWorkout, runs: [(minutes: Double, activity: Activity)], tolerance: Double = 0.10 // explicit: the default is tested apart
    ) throws -> TemplateProgression {
        var plans: [PlannedActivity] = []
        var workouts: [StructuredWorkout] = []
        var activities: [UUID: Activity] = [:]
        for run in runs {
            let planned = try workout(minutes: run.minutes)
            workouts.append(planned)
            activities[run.activity.id] = run.activity
            plans.append(PlannedActivity(workoutID: planned.id, date: run.activity.start, completedActivityID: run.activity.id))
        }
        return TemplateProgression(
            workout: reference, plans: plans, workouts: workouts, activities: activities, athlete: athlete, tolerance: tolerance)
    }

    @Test("runs within 10 % of every parameter match, others do not")
    func tolerance() throws {
        let reference = try workout(minutes: 40)
        let result = try progression(reference: reference, runs: [
            (36, activity(days: 1, watts: 200)), (44, activity(days: 2, watts: 210)),
            (35, activity(days: 3, watts: 220)), (60, activity(days: 4, watts: 230)),
        ])
        #expect(result.entries.count == 2)
        #expect(result.entries.map(\.averageWatts) == [200, 210])
    }

    @Test("entries are oldest first, however the plans are listed")
    func sorted() throws {
        let reference = try workout(minutes: 40)
        let result = try progression(reference: reference, runs: [
            (40, activity(days: 9, watts: 1)), (40, activity(days: 2, watts: 2)), (40, activity(days: 5, watts: 3)),
        ])
        #expect(result.entries.map(\.averageWatts) == [2, 3, 1])
    }

    @Test("a different template matches nothing, and neither does a workout without one")
    func otherTemplate() throws {
        let reference = try workout(minutes: 40)
        let plain = StructuredWorkout(name: "Plain", sport: .running, blocks: [])
        let other = TemplateProgression(
            workout: plain, plans: [], workouts: [], activities: [:], athlete: athlete)
        #expect(other.entries.isEmpty)
        let different = WorkoutTemplate(name: "Other", sport: .running, parameters: template.parameters, blocks: template.blocks)
        let foreign = try different.instantiate(values: ["duration": 2400])
        let run = activity(days: 1, watts: 200)
        let result = TemplateProgression(
            workout: reference,
            plans: [PlannedActivity(workoutID: foreign.id, date: run.start, completedActivityID: run.id)],
            workouts: [foreign], activities: [run.id: run], athlete: athlete)
        #expect(result.entries.isEmpty)
    }

    @Test("a plan without a completed activity is left out")
    func notDone() throws {
        let reference = try workout(minutes: 40)
        let planned = try workout(minutes: 40)
        let result = TemplateProgression(
            workout: reference, plans: [PlannedActivity(workoutID: planned.id, date: origin)], workouts: [planned],
            activities: [:], athlete: athlete)
        #expect(result.entries.isEmpty)
    }

    @Test("an activity gives its grade-adjusted pace with altitude and its power with a power series")
    func figures() throws {
        let reference = try workout(minutes: 40)
        let result = try progression(reference: reference, runs: [
            (40, activity(days: 1, watts: 250)), (40, activity(days: 2, altitude: false)), (40, activity(days: 3, watts: 240, altitude: false)),
        ])
        #expect(result.entries.count == 2, "an activity with neither altitude nor power is left out")
        #expect(result.entries[0].gradeAdjustedSecondsPerKilometer != nil)
        #expect(result.entries[0].averageWatts == 250)
        #expect(result.entries[1].gradeAdjustedSecondsPerKilometer == nil)
        #expect(result.hasGradeAdjustedPace && result.hasPower)
    }

    @Test("a climbing run has a grade-adjusted pace faster than its pace")
    func gapFasterThanPace() throws {
        let reference = try workout(minutes: 40)
        let result = try progression(reference: reference, runs: [(40, activity(days: 1, speed: 3))])
        let pace = 1000 / 3.0
        let gap = try #require(result.entries.first?.gradeAdjustedSecondsPerKilometer)
        #expect(gap < pace)
    }

    @Test("the same activity linked from two plans counts once")
    func duplicate() throws {
        let reference = try workout(minutes: 40)
        let planned = try workout(minutes: 40)
        let run = activity(days: 1, watts: 200)
        let result = TemplateProgression(
            workout: reference,
            plans: [
                PlannedActivity(workoutID: planned.id, date: run.start, completedActivityID: run.id),
                PlannedActivity(workoutID: planned.id, date: run.start, completedActivityID: run.id),
            ],
            workouts: [planned], activities: [run.id: run], athlete: athlete)
        #expect(result.entries.count == 1)
    }

    @Test("the default tolerance is 20 %: 32 to 50 minutes against 40, not 31 or 51")
    func defaultTolerance() {
        #expect(TemplateProgression.defaultTolerance == 0.20)
        let id = UUID()
        func made(_ minutes: Double) -> StructuredWorkout {
            StructuredWorkout(name: "W", sport: .running, blocks: [], templateID: id, parameterValues: ["d": minutes * 60])
        }
        let tolerance = TemplateProgression.defaultTolerance
        for minutes in [32.0, 40, 50] { #expect(TemplateProgression.matches(made(minutes), made(40), tolerance: tolerance), "\(minutes)") }
        for minutes in [31.0, 51, 60] { #expect(!TemplateProgression.matches(made(minutes), made(40), tolerance: tolerance), "\(minutes)") }
        #expect(TemplateProgression.matches(made(40), made(50), tolerance: tolerance), "40 against 50 is 20 % of the larger")
    }

    @Test("matching is symmetric: 36 against 40 minutes either way")
    func symmetric() {
        let id = UUID()
        func made(_ minutes: Double) -> StructuredWorkout {
            StructuredWorkout(name: "W", sport: .running, blocks: [], templateID: id, parameterValues: ["d": minutes * 60])
        }
        #expect(TemplateProgression.matches(made(36), made(40), tolerance: 0.1))
        #expect(TemplateProgression.matches(made(40), made(36), tolerance: 0.1))
        #expect(!TemplateProgression.matches(made(35), made(40), tolerance: 0.1))
        #expect(!TemplateProgression.matches(made(40), made(35), tolerance: 0.1))
    }

    @Test("parameters must be the same set, each within the tolerance")
    func parameterSets() {
        let id = UUID()
        func made(_ values: [String: Double]) -> StructuredWorkout {
            StructuredWorkout(name: "W", sport: .running, blocks: [], templateID: id, parameterValues: values)
        }
        let reference = made(["a": 600, "b": 1200])
        #expect(TemplateProgression.matches(made(["a": 630, "b": 1100]), reference, tolerance: 0.1))
        #expect(!TemplateProgression.matches(made(["a": 630, "b": 1000]), reference, tolerance: 0.1))
        #expect(TemplateProgression.matches(reference, made(["a": 630, "b": 1100]), tolerance: 0.1), "the other way round")
        #expect(!TemplateProgression.matches(made(["a": 600]), reference, tolerance: 0.1))
        #expect(TemplateProgression.matches(made(["a": 660, "b": 1200]), reference, tolerance: 0.1), "exactly on the limit matches")
    }
}

@Suite("TrainingModel.templateProgression")
@MainActor
struct TemplateProgressionModelTests {
    private let origin = Date(timeIntervalSince1970: 1_700_000_000)

    @Test("it reads the activities of the matching plans from the store, the shown plan included")
    func fromStore() async throws {
        let store = InMemoryStore()
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store,
            cycleStore: store, raceStore: store, athleteStore: store)
        let model = TrainingModel(stores: stores, athlete: .fixture())
        let template = WorkoutTemplate(
            name: "Tempo", sport: .running,
            parameters: [WorkoutTemplateParameter(key: "duration", name: "Duration", unit: .minutes, defaultValue: 2400)],
            blocks: [TemplateBlock(steps: [TemplateStep(kind: .work, goal: .time(.parameter("duration")), target: .heartRateZone(3))])])
        var shown: PlannedActivity?
        for (index, minutes) in [40.0, 42, 90].enumerated() {
            let workout = try template.instantiate(values: ["duration": minutes * 60])
            let start = origin.addingTimeInterval(Double(index) * 86_400)
            var activity = Activity(source: .manual, sport: .running, start: start, duration: 2400)
            activity.powerSamples = [PowerSample(time: start, watts: 200 + Double(index))]
            try await store.upsert([activity])
            try await model.add(workout)
            let plan = PlannedActivity(workoutID: workout.id, date: start, completedActivityID: activity.id)
            try await model.add(plan)
            if index == 0 { shown = plan }
        }
        let result = try await model.templateProgression(for: try #require(shown))
        #expect(result.entries.map(\.averageWatts) == [200, 201], "the 90-minute run is too different")
    }

    @Test("a workout without a template has no progression")
    func noTemplate() async throws {
        let store = InMemoryStore()
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store,
            cycleStore: store, raceStore: store, athleteStore: store)
        let model = TrainingModel(stores: stores, athlete: .fixture())
        let workout = StructuredWorkout(name: "Plain", sport: .running, blocks: [])
        let plan = PlannedActivity(workoutID: workout.id, date: origin)
        try await model.add(workout)
        try await model.add(plan)
        #expect(try await model.templateProgression(for: plan).entries.isEmpty)
    }
}
