import Foundation
import Testing
@testable import TrainingCore

@Suite("CalendarExport")
struct CalendarExportTests {
    /// 2023-11-14 00:00 UTC, so `day(n)` is midnight UTC n days later.
    private func day(_ offset: Int, hour: Double = 0) -> Date {
        Date(timeIntervalSince1970: 1_699_920_000 + Double(offset) * 86400 + hour * 3600)
    }

    private let athlete = AthleteProfile.fixture(restingHeartRateBPM: 50, maxHeartRateBPM: 190)
    private let tempoTemplate = WorkoutTemplate(name: "Tempo Run", sport: .running, parameters: [], blocks: [])

    private func workout(name: String = "Tempo 3 × 8 min", templateID: UUID? = nil) -> StructuredWorkout {
        StructuredWorkout(
            name: name, sport: .running,
            blocks: [WorkoutBlock(steps: [WorkoutStep(kind: .work, goal: .time(1800), target: .heartRateZone(3))])],
            templateID: templateID
        )
    }

    /// A 30-minute run at a steady 150 bpm, starting at `hour` on `day`.
    private func run(on dayOffset: Int, hour: Double = 7, distance: Double = 6000) -> Activity {
        let start = day(dayOffset, hour: hour)
        let samples = (0..<360).map { HeartRateSample(time: start.addingTimeInterval(Double($0) * 5), bpm: 150) }
        return Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 1800, distanceMeters: distance, heartRate: samples)
    }

    private func build(
        activities: [Activity] = [], plans: [PlannedActivity] = [], workouts: [StructuredWorkout] = [],
        metrics: [FitnessMetrics] = [], from first: Int = 0, through last: Int = 6, today: Int = 3
    ) -> CalendarExport {
        CalendarExportBuilder().build(
            from: day(first), through: day(last, hour: 12),
            activities: activities, plans: plans, workouts: workouts, templates: [tempoTemplate],
            metrics: metrics, athlete: athlete, today: day(today, hour: 9), generatedAt: day(today, hour: 9)
        )
    }

    @Test("every day of the period is present, in order, including empty ones")
    func everyDayPresent() {
        let export = build(from: 0, through: 6)

        #expect(export.days.map(\.date) == ["2023-11-14", "2023-11-15", "2023-11-16", "2023-11-17", "2023-11-18", "2023-11-19", "2023-11-20"])
        #expect(export.firstDay == "2023-11-14")
        #expect(export.lastDay == "2023-11-20")
        #expect(export.timeZone == athlete.timeZone.identifier)
        #expect(export.days.allSatisfy { $0.activities.isEmpty && $0.metrics == nil })
    }

    @Test("a completed activity carries its measured TRIMP, sport, start, duration and distance")
    func completedActivity() throws {
        let activity = run(on: 1)

        let entry = try #require(build(activities: [activity]).days[1].activities.first)

        #expect(entry.status == .completed)
        #expect(entry.start == activity.start)
        #expect(entry.sport == "running")
        #expect(entry.name == nil)
        #expect(entry.trimpSource == .heartRate)
        #expect((entry.trimp ?? 0) > 0)
        #expect(entry.durationSeconds == 1800)
        #expect(entry.distanceMeters == 6000)
        #expect(entry.intensity != nil)
        #expect(entry.plan == nil)
    }

    @Test("a fulfilled plan rides along on its activity and gets no entry of its own")
    func fulfilledPlanRidesAlong() throws {
        let tempo = workout(templateID: tempoTemplate.id)
        let activity = run(on: 1)
        let plan = PlannedActivity(workoutID: tempo.id, date: day(1), completedActivityID: activity.id, notes: "Drive up first")

        let entries = build(activities: [activity], plans: [plan], workouts: [tempo]).days[1].activities

        #expect(entries.count == 1)
        let entry = try #require(entries.first)
        #expect(entry.status == .completed)
        #expect(entry.name == "Tempo 3 × 8 min")
        #expect(entry.template == "Tempo Run")
        #expect(entry.notes == "Drive up first")
        let planned = try #require(entry.plan)
        #expect(planned.name == "Tempo 3 × 8 min")
        #expect(planned.trimpSource == .estimated)
        #expect(planned.durationSeconds == 1800)
    }

    @Test("a missed plan is left out; today's and future unfulfilled plans are included")
    func missedPlansLeftOut() {
        let easy = workout(name: "Easy")
        let missed = PlannedActivity(workoutID: easy.id, date: day(2))
        let today = PlannedActivity(workoutID: easy.id, date: day(3))
        let future = PlannedActivity(workoutID: easy.id, date: day(5))

        let export = build(plans: [missed, today, future], workouts: [easy], today: 3)

        #expect(export.days[2].activities.isEmpty)
        #expect(export.days[3].activities.map(\.status) == [.planned])
        #expect(export.days[5].activities.map(\.name) == ["Easy"])
    }

    @Test("a planned workout carries expected TRIMP, duration and its override when set")
    func plannedValues() throws {
        let tempo = workout(templateID: tempoTemplate.id)
        let estimated = PlannedActivity(workoutID: tempo.id, date: day(4))
        let overridden = PlannedActivity(workoutID: tempo.id, date: day(5), expectedLoadOverride: 77)

        let export = build(plans: [estimated, overridden], workouts: [tempo])

        let first = try #require(export.days[4].activities.first)
        #expect(first.status == .planned)
        #expect(first.start == nil)
        #expect(first.template == "Tempo Run")
        #expect(first.trimpSource == .estimated)
        #expect((first.trimp ?? 0) > 0)
        #expect(first.durationSeconds == 1800)
        #expect(first.distanceMeters != nil)
        #expect(first.intensity != nil)
        let second = try #require(export.days[5].activities.first)
        #expect(second.trimp == 77)
        #expect(second.trimpSource == .override)
    }

    @Test("a plan whose workout is missing is left out")
    func planWithoutWorkoutLeftOut() {
        let orphan = PlannedActivity(workoutID: UUID(), date: day(5))

        #expect(build(plans: [orphan]).days[5].activities.isEmpty)
    }

    @Test("metrics are attached per day, with undefined monotony and strain as nil")
    func metricsAttached() throws {
        let flat = FitnessMetrics(
            day: day(2), load: 0, ctl: 40, atl: 30, tsb: 10, monotony: .nan, strain: .nan, isProjected: false, isWarmingUp: false
        )

        let metrics = try #require(build(metrics: [flat]).days[2].metrics)

        #expect(metrics.ctl == 40)
        #expect(metrics.tsb == 10)
        #expect(metrics.monotony == nil)
        #expect(metrics.strain == nil)
    }

    @Test("days are calendar days in the athlete's time zone: a late-evening run stays on its own day")
    func athleteTimeZoneDays() throws {
        let amsterdam = AthleteProfile.fixture(restingHeartRateBPM: 50, maxHeartRateBPM: 190, timeZoneIdentifier: "Europe/Amsterdam")
        // 2023-11-15 23:30 in Amsterdam is 22:30 UTC.
        let lateRun = Activity(source: .healthKit(UUID()), sport: .running, start: Date(timeIntervalSince1970: 1_700_087_400), duration: 1200)

        let export = CalendarExportBuilder().build(
            from: lateRun.start.addingTimeInterval(-86400), through: lateRun.start.addingTimeInterval(86400),
            activities: [lateRun], plans: [], workouts: [], templates: [], metrics: [],
            athlete: amsterdam, today: lateRun.start, generatedAt: lateRun.start
        )

        #expect(export.timeZone == "Europe/Amsterdam")
        #expect(export.days.map(\.date) == ["2023-11-14", "2023-11-15", "2023-11-16"])
        #expect(export.days.map(\.activities.count) == [0, 1, 0])
    }

    @Test("an activity without heart rate is scored from perceived exertion, and says so")
    func perceivedExertionSource() throws {
        let start = day(1, hour: 7)
        let noHeartRate = Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 2400, perceivedExertion: 6)

        let entry = try #require(build(activities: [noHeartRate]).days[1].activities.first)

        #expect(entry.trimpSource == .perceivedExertion)
        #expect((entry.trimp ?? 0) > 0)
    }

    @Test("a manually entered load is labelled manual, not as a plan override")
    func manualLoadLabel() {
        #expect(CalendarExportBuilder.trimpSource(for: .manual) == .manual)
        #expect(CalendarExportBuilder.trimpSource(for: .exponentialTRIMP) == .heartRate)
    }

    private func intervals() -> StructuredWorkout {
        StructuredWorkout(name: "4 × 400 m", sport: .running, blocks: [
            WorkoutBlock(steps: [WorkoutStep(kind: .warmup, goal: .time(600), target: .heartRateZone(2))]),
            WorkoutBlock(steps: [
                WorkoutStep(kind: .work, goal: .distance(400), target: .heartRateZone(5)),
                WorkoutStep(kind: .recovery, goal: .time(90))
            ], repetitions: 4),
            WorkoutBlock(steps: [WorkoutStep(kind: .cooldown, goal: .open, target: .rpe(2))])
        ])
    }

    @Test("a planned workout lists its steps with repetitions expanded, durations, distances and targets")
    func plannedSteps() throws {
        let workout = intervals()
        let export = build(plans: [PlannedActivity(workoutID: workout.id, date: day(4))], workouts: [workout])

        let steps = try #require(export.days[4].activities.first).steps
        #expect(steps.count == 1 + 4 * 2 + 1)
        let repeated: [String] = Array(repeating: ["work", "recovery"], count: 4).flatMap { $0 }
        let expectedKinds: [String] = ["warmup"] + repeated + ["cooldown"]
        #expect(steps.map(\.kind) == expectedKinds)
        #expect(steps[1].block == 1 && steps[1].repetition == 1)
        #expect(steps[7].block == 1 && steps[7].repetition == 4)
        #expect(steps[0].goal == "time" && steps[0].durationSeconds == 600)
        #expect(steps[1].goal == "distance" && steps[1].distanceMeters == 400)
        #expect(steps[1].durationSeconds > 0)
        #expect(steps[1].target == CalendarExport.Target(type: "heartRateZone", zone: 5, rpe: nil, min: nil, max: nil))
        #expect(steps[2].target == nil)
        #expect(steps[2].distanceMeters != nil)
        #expect(steps[9].goal == "open" && steps[9].target?.rpe == 2)
    }

    @Test("a step's companion target is exported, and a file without one reads as nil")
    func companionTargetExported() throws {
        let workout = StructuredWorkout(name: "Z4", sport: .running, blocks: [WorkoutBlock(steps: [
            WorkoutStep(kind: .work, goal: .time(600), target: .heartRateRange(162, 176), companionTarget: .pace(230...250)),
            WorkoutStep(kind: .cooldown, goal: .time(300), target: .rpe(2)),
        ])])
        let export = build(plans: [PlannedActivity(workoutID: workout.id, date: day(4))], workouts: [workout])
        let steps = try #require(export.days[4].activities.first).steps
        let companion = try #require(steps[0].companionTarget)
        #expect(CalendarImportPlanner.target(from: companion) == .pace(230...250))
        #expect(steps[1].companionTarget == nil)
        let data = try JSONEncoder().encode(steps[1])
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["companionTarget"] = nil
        let old = try JSONDecoder().decode(CalendarExport.Step.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(old.companionTarget == nil)
    }

    @Test("step durations and distances add up to the entry's totals")
    func stepTotals() throws {
        let workout = intervals()
        let export = build(plans: [PlannedActivity(workoutID: workout.id, date: day(4))], workouts: [workout])
        let entry = try #require(export.days[4].activities.first)
        let duration = try #require(entry.durationSeconds)
        let distance = try #require(entry.distanceMeters)
        #expect(abs(entry.steps.map(\.durationSeconds).reduce(0, +) - duration) < 0.001)
        #expect(abs(entry.steps.compactMap(\.distanceMeters).reduce(0, +) - distance) < 0.001)
    }

    @Test("range targets and zero-repetition blocks")
    func targetsAndEmptyBlocks() throws {
        let workout = StructuredWorkout(name: "Targets", sport: .running, blocks: [
            WorkoutBlock(steps: [WorkoutStep(kind: .work, goal: .time(60), target: .heartRateRange(140, 150))]),
            WorkoutBlock(steps: [WorkoutStep(kind: .work, goal: .time(60), target: .pace(3.5...4.0))]),
            WorkoutBlock(steps: [WorkoutStep(kind: .work, goal: .time(60), target: .power(200...220))]),
            WorkoutBlock(steps: [WorkoutStep(kind: .work, goal: .time(60))], repetitions: 0)
        ])
        let export = build(plans: [PlannedActivity(workoutID: workout.id, date: day(4))], workouts: [workout])
        let steps = try #require(export.days[4].activities.first).steps
        #expect(steps.count == 3)
        #expect(steps[0].target == CalendarExport.Target(type: "heartRateRange", zone: nil, rpe: nil, min: 140, max: 150))
        #expect(steps[1].target == CalendarExport.Target(type: "pace", zone: nil, rpe: nil, min: 3.5, max: 4.0))
        #expect(steps[2].target == CalendarExport.Target(type: "power", zone: nil, rpe: nil, min: 200, max: 220))
    }

    @Test("zone positions are exported as a range of positions and read back; positions outside 1 to 6 are refused")
    func zonePositionsRoundTrip() throws {
        let workout = StructuredWorkout(name: "Z3.0-3.4", sport: .running, blocks: [WorkoutBlock(steps: [
            WorkoutStep(kind: .work, goal: .time(600), target: .heartRateZoneRange(3.0...3.4), companionTarget: .pace(260...270)),
        ])])
        let export = build(plans: [PlannedActivity(workoutID: workout.id, date: day(4))], workouts: [workout])
        let step = try #require(export.days[4].activities.first).steps[0]
        let target = try #require(step.target)
        #expect(target == CalendarExport.Target(type: "heartRateZoneRange", zone: nil, rpe: nil, min: 3.0, max: 3.4))
        #expect(CalendarImportPlanner.target(from: target) == .heartRateZoneRange(3.0...3.4))
        for (low, high) in [(0.5, 2.0), (4.0, 6.5), (3.4, 3.0)] {
            let bad = CalendarExport.Target(type: "heartRateZoneRange", zone: nil, rpe: nil, min: low, max: high)
            #expect(CalendarImportPlanner.target(from: bad) == nil)
        }
    }

    @Test("a phase-intensity step is exported as that and read back")
    func phaseIntensityRoundTrip() throws {
        let workout = StructuredWorkout(name: "Phase", sport: .running, blocks: [WorkoutBlock(steps: [
            WorkoutStep(kind: .work, goal: .time(300), target: .phaseIntensity),
        ])])
        let export = build(plans: [PlannedActivity(workoutID: workout.id, date: day(4))], workouts: [workout])
        let step = try #require(export.days[4].activities.first).steps[0]
        let target = try #require(step.target)
        #expect(target == CalendarExport.Target(type: "phaseIntensity", zone: nil, rpe: nil, min: nil, max: nil))
        #expect(CalendarImportPlanner.target(from: target) == .phaseIntensity)
    }

    @Test("steps survive a JSON round trip")
    func stepsRoundTrip() throws {
        let workout = intervals()
        let export = build(plans: [PlannedActivity(workoutID: workout.id, date: day(4))], workouts: [workout])
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(CalendarExport.self, from: export.jsonData())
        #expect(decoded.days[4].activities.first?.steps == export.days[4].activities.first?.steps)
    }

    @Test("without heart-rate zone settings a time step has no projected distance, a distance step keeps its goal")
    func stepsWithoutZoneSettings() throws {
        var bare = athlete
        bare.heartRateZoneHistory = []
        let workout = intervals()
        let export = CalendarExportBuilder().build(
            from: day(0), through: day(6, hour: 12), activities: [],
            plans: [PlannedActivity(workoutID: workout.id, date: day(4))], workouts: [workout], templates: [],
            metrics: [], athlete: bare, today: day(3, hour: 9), generatedAt: day(3, hour: 9)
        )

        let steps = try #require(export.days[4].activities.first).steps
        #expect(steps[0].distanceMeters == nil)
        #expect(steps[1].distanceMeters == 400)
    }

    @Test("a completed activity carries its fulfilled plan's steps, and none without a plan")
    func completedSteps() throws {
        let workout = intervals()
        let linked = run(on: 1)
        var plan = PlannedActivity(workoutID: workout.id, date: day(1))
        plan.completedActivityID = linked.id

        let export = build(activities: [linked, run(on: 2)], plans: [plan], workouts: [workout])

        #expect(try #require(export.days[1].activities.first).steps.count == 10)
        #expect(try #require(export.days[2].activities.first).steps.isEmpty)
    }

    @Test("steps are always written to the JSON, as an empty array when there are none")
    func stepsInJSON() throws {
        let json = try #require(String(data: build(activities: [run(on: 1)]).jsonData(), encoding: .utf8))
        #expect(json.contains("\"steps\" : ["))
    }

    @Test("JSON writes null for missing values, so every entry has the same keys, and decodes back")
    func jsonShape() throws {
        let easy = workout(name: "Easy")
        let export = build(
            activities: [run(on: 1)], plans: [PlannedActivity(workoutID: easy.id, date: day(5))], workouts: [easy]
        )

        let data = try export.jsonData()
        let json = try #require(String(data: data, encoding: .utf8))

        #expect(json.contains("\"plan\" : null"))
        #expect(json.contains("\"start\" : null"))
        #expect(json.contains("\"metrics\" : null"))
        #expect(json.contains("\"date\" : \"2023-11-15\""))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(CalendarExport.self, from: data).days.count == export.days.count)
    }

    @Test("a day-light-saving change doesn't shift or repeat days, and activities stay on their local day")
    func daylightSavingChange() {
        let amsterdam = AthleteProfile.fixture(restingHeartRateBPM: 50, maxHeartRateBPM: 190, timeZoneIdentifier: "Europe/Amsterdam")
        // Clocks go back on 2023-10-29, a 25-hour day. 22:30 UTC is 23:30 that evening in
        // Amsterdam; an hour later it's 00:30 on the 30th.
        let lateOn29 = Activity(source: .healthKit(UUID()), sport: .running, start: Date(timeIntervalSince1970: 1_698_618_600), duration: 1200)
        let earlyOn30 = Activity(source: .healthKit(UUID()), sport: .running, start: Date(timeIntervalSince1970: 1_698_622_200), duration: 1200)

        let export = CalendarExportBuilder().build(
            from: Date(timeIntervalSince1970: 1_698_447_600), through: Date(timeIntervalSince1970: 1_698_624_000),
            activities: [lateOn29, earlyOn30], plans: [], workouts: [], templates: [], metrics: [],
            athlete: amsterdam, today: earlyOn30.start, generatedAt: earlyOn30.start
        )

        #expect(export.days.map(\.date) == ["2023-10-28", "2023-10-29", "2023-10-30"])
        #expect(export.days.map(\.activities.count) == [0, 1, 1])
    }

    @Test("a completed activity that fulfilled a plan missing from the library keeps its entry, without plan details")
    func fulfilledPlanWithoutWorkout() throws {
        let activity = run(on: 1)
        let plan = PlannedActivity(workoutID: UUID(), date: day(1), completedActivityID: activity.id)

        let entries = build(activities: [activity], plans: [plan]).days[1].activities

        #expect(entries.count == 1)
        let entry = try #require(entries.first)
        #expect(entry.status == .completed)
        #expect(entry.name == nil)
        #expect(entry.template == nil)
        #expect(entry.plan == nil)
    }

    @Test("a plan fulfilled by an activity outside the period is left out as missed, not listed as planned")
    func planFulfilledJustOutsidePeriod() {
        let afterMidnight = run(on: 7, hour: 0.5)
        let plan = PlannedActivity(workoutID: workout().id, date: day(6), completedActivityID: afterMidnight.id)

        let export = build(plans: [plan], workouts: [workout()], from: 0, through: 6, today: 10)

        #expect(export.days[6].activities.isEmpty)
    }

    @Test("a heart-rate recording that gives exactly zero load has no TRIMP, rather than a zero labelled heartRate")
    func zeroHeartRateLoadIsNil() throws {
        // Two samples an hour apart: the gap is a pause, so there is no segment to integrate.
        let start = day(1, hour: 7)
        let sparse = Activity(
            source: .healthKit(UUID()), sport: .running, start: start, duration: 3600,
            heartRate: [HeartRateSample(time: start, bpm: 150), HeartRateSample(time: start.addingTimeInterval(3600), bpm: 150)]
        )

        let entry = try #require(build(activities: [sparse]).days[1].activities.first)

        #expect(entry.trimp == nil)
        #expect(entry.trimpSource == nil)
    }
}

@MainActor
@Suite("TrainingModel.calendarExport", .serialized)
struct TrainingModelCalendarExportTests {
    private func day(_ offset: Int, hour: Double = 0) -> Date {
        Date(timeIntervalSince1970: 1_699_920_000 + Double(offset) * 86400 + hour * 3600)
    }

    private func run(on dayOffset: Int, hour: Double = 7, distance: Double = 6000) -> Activity {
        let start = day(dayOffset, hour: hour)
        let samples = (0..<360).map { HeartRateSample(time: start.addingTimeInterval(Double($0) * 5), bpm: 150) }
        return Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 1800, distanceMeters: distance, heartRate: samples)
    }

    private func makeModel() -> (InMemoryStore, TrainingModel) {
        let store = InMemoryStore()
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store,
            cycleStore: store, raceStore: store, athleteStore: store
        )
        return (store, TrainingModel(stores: stores, athlete: .fixture(restingHeartRateBPM: 50, maxHeartRateBPM: 190)))
    }

    @Test("the export reads the store and leaves the model's loaded state alone")
    func leavesModelAlone() async throws {
        let (store, model) = makeModel()
        try await store.upsert([run(on: 2)])

        let export = try await model.calendarExport(from: day(0), through: day(6), asOf: day(6))

        #expect(model.activities.isEmpty)
        #expect(model.metrics.isEmpty)
        #expect(export.days[2].activities.count == 1)
    }

    @Test("CTL is warmed up from history before the period, matching a full-history series")
    func warmedUpMetrics() async throws {
        let (store, model) = makeModel()
        // Three months of runs every other day before the period, and one inside it.
        try await store.upsert(stride(from: -90, to: 0, by: 2).map { run(on: $0) } + [run(on: 2)])

        let export = try await model.calendarExport(from: day(0), through: day(6), asOf: day(6))
        try await model.load(in: day(-120)...day(6), asOf: day(6))

        let exported = try #require(export.days[3].metrics)
        let full = try #require(model.metrics.first { CalendarExportBuilder.dayString($0.day, calendar: Self.utc) == "2023-11-17" })
        #expect(exported.ctl > 10)
        #expect(abs(exported.ctl - full.ctl) < 0.01)
        #expect(abs(exported.atl - full.atl) < 0.01)
    }

    @Test("a future period (the season plan) carries fitness forward from past training, then projects it")
    func futurePeriodWarmsUpFromPast() async throws {
        let (store, model) = makeModel()
        try await store.upsert(stride(from: -60, to: 0, by: 2).map { run(on: $0) })

        let export = try await model.calendarExport(from: day(10), through: day(20), asOf: day(0, hour: 12))

        let ctl = export.days.compactMap { $0.metrics?.ctl }
        #expect(ctl.count == 11)
        #expect((ctl.first ?? 0) > 5)
        #expect(zip(ctl, ctl.dropFirst()).allSatisfy { $0 >= $1 })
        #expect(export.days.allSatisfy { $0.metrics?.isProjected == true })
        #expect(export.days.allSatisfy { $0.activities.isEmpty })
    }

    @Test("a joined activity is exported once, with its pieces' combined distance")
    func joinedActivityExportedOnce() async throws {
        let (store, model) = makeModel()
        let first = run(on: 2, hour: 7, distance: 700)
        let second = run(on: 2, hour: 7.6, distance: 5200)
        try await store.upsert([first, second])
        try await model.load(in: day(0)...day(6), asOf: day(6))
        try await model.joinActivities(first.id, second.id, asOf: day(6))

        let export = try await model.calendarExport(from: day(0), through: day(6), asOf: day(6))

        #expect(export.days[2].activities.count == 1)
        #expect(export.days[2].activities.first?.distanceMeters == 5900)
    }

    @Test("cancelling the calling task cancels the export")
    func cancellationStopsExport() async throws {
        let (store, model) = makeModel()
        try await store.upsert([run(on: 2)])

        let task = Task { try await model.calendarExport(from: day(0), through: day(6), asOf: day(6)) }
        task.cancel()

        await #expect(throws: CancellationError.self) { try await task.value }
    }

    private static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }
}
