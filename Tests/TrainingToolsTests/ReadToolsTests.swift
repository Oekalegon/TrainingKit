import Foundation
import Testing
import TrainingCore
@testable import TrainingTools

@Suite("Read-only Training tools (KIT-15)")
struct ReadToolsTests {
    /// Noon UTC on a Saturday, so weeks (Monday first) are easy to count.
    private let today = Date(timeIntervalSince1970: 1_766_232_000)  // 2025-12-20T12:00:00Z, a Saturday

    private func day(_ offset: Int, hour: Int = 8) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let start = calendar.startOfDay(for: today)
        return calendar.date(byAdding: .day, value: offset, to: start)!.addingTimeInterval(Double(hour) * 3_600)
    }

    private func makeContext(activities: [Activity] = []) async throws -> (ToolContext, InMemoryStore) {
        let store = InMemoryStore()
        let athlete = AthleteProfile.fixture()
        try await store.save(athlete)
        try await store.upsert(activities)
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store, athleteStore: store)
        let sandbox = try await PlanSandbox(snapshotOf: stores)
        return (ToolContext(stores: stores, sandbox: sandbox, today: today, athlete: athlete), store)
    }

    private func activity(_ offset: Int, sport: Sport = .running, load: Double = 50, title: String? = nil) -> Activity {
        var activity = Activity(source: .manual, sport: sport, start: day(offset), duration: 3_000)
        activity.importedLoad = load
        activity.distanceMeters = 8_000
        activity.title = title
        return activity
    }

    @Test("the profile has thresholds and the curve in use, and never the name, sex or birth date")
    func profile() async throws {
        let (context, _) = try await makeContext()
        let output = try await GetAthleteProfileTool().run(NoToolInput(), context: context)
        #expect(output.today == "2025-12-20" && output.timeZone == context.athlete.timeZone.identifier)
        #expect(output.heartRate?.restingBPM == 50 && output.heartRate?.maxBPM == 190)
        #expect(output.thresholdPaceSecondsPerKilometer == 240)
        #expect(!output.gradeCurve.isPersonal && output.gradeCurve.uphillScale == 1)
        let json = String(decoding: try JSONEncoder().encode(output), as: UTF8.self)
        #expect(!json.contains("Test Athlete") && !json.contains("dateOfBirth") && !json.contains("sex"))
    }

    @Test("the profile has each weekday's running availability and run types, the week's first day first")
    func runningDays() async throws {
        var (context, _) = try await makeContext()
        #expect(try await GetAthleteProfileTool().run(NoToolInput(), context: context).runningDays.isEmpty)

        var athlete = context.athlete
        athlete.weekStartsOn = .monday
        athlete.runAvailability = RunAvailability(
            slots: [.tuesday: [.evening, .morning], .friday: [.morning], .sunday: [.morning]],
            slotOptions: [.tuesday: [.evening: SlotOptions(longRunPossible: false, trackAvailable: true)]],
            runsPerDay: [.tuesday: 2], dayRunTypes: [.sunday: [.long]], preferablyFree: [.friday])
        context = ToolContext(stores: context.stores, sandbox: context.sandbox, today: context.today, athlete: athlete)
        let days = try await GetAthleteProfileTool().run(NoToolInput(), context: context).runningDays

        #expect(days.map(\.weekday) == ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"])
        let monday = days[0], tuesday = days[1], friday = days[4], sunday = days[6]
        #expect(!monday.available && monday.parts.isEmpty && monday.runs == 0 && monday.allowedRunTypes.isEmpty)
        #expect(tuesday.parts == ["morning", "evening"] && tuesday.longRunParts == ["morning"] && tuesday.trackParts == ["evening"])
        #expect(tuesday.runs == 2 && !tuesday.preferablyFree && tuesday.namedRunTypes.isEmpty)
        #expect(tuesday.allowedRunTypes == ["recovery", "easy", "long", "threshold", "interval"], "a day naming nothing allows every type")
        #expect(friday.preferablyFree && friday.runs == 1)
        #expect(sunday.namedRunTypes == ["long"] && sunday.allowedRunTypes.contains("long") && sunday.allowedRunTypes.contains("easy"))
    }

    @Test("activities come newest first, filtered by day range and sport, with the load and how it was worked out")
    func listing() async throws {
        let (context, _) = try await makeContext(activities: [
            activity(-10), activity(-3, title: "Tempo"), activity(-1, sport: .cycling), activity(-40)])
        let tool = ListActivitiesTool()
        let all = try await tool.run(.init(from: "2025-11-20", to: "2025-12-20"), context: context)
        #expect(all.matched == 3 && all.activities.map(\.date) == ["2025-12-19", "2025-12-17", "2025-12-10"])
        #expect(all.activities[1].title == "Tempo" && all.activities[1].load == 50)
        let running = try await tool.run(.init(from: "2025-11-20", to: "2025-12-20", sport: "run"), context: context)
        #expect(running.activities.map(\.sport) == ["running", "running"])
        let limited = try await tool.run(.init(from: "2025-11-20", to: "2025-12-20", limit: 1), context: context)
        #expect(limited.activities.count == 1 && limited.truncated && limited.matched == 3)
        let lastDay = try await tool.run(.init(from: "2025-12-19", to: "2025-12-19"), context: context)
        #expect(lastDay.activities.count == 1, "the end day is included")
    }

    @Test("a bad date, a backwards range or an unknown sport is an error the model can read")
    func listingErrors() async throws {
        let (context, _) = try await makeContext()
        let tool = ListActivitiesTool()
        await #expect(throws: ToolDay.InvalidDay.self) { try await tool.run(.init(from: "20-12-2025", to: "2025-12-20"), context: context) }
        await #expect(throws: ToolDay.InvalidDay.self) { try await tool.run(.init(from: "2025-02-30", to: "2025-03-01"), context: context) }
        await #expect(throws: ToolDay.RangeError.self) { try await tool.run(.init(from: "2025-12-20", to: "2025-12-01"), context: context) }
        await #expect(throws: ListActivitiesTool.UnknownSport.self) {
            try await tool.run(.init(from: "2025-12-01", to: "2025-12-20", sport: "curling"), context: context)
        }
        #expect(ToolDay.InvalidDay(text: "x").errorDescription?.contains("yyyy-MM-dd") == true)
    }

    @Test("fitness rows are daily for a short range with CTL, ATL and TSB from the same series as the planner")
    func dailyFitness() async throws {
        let (context, _) = try await makeContext(activities: (1...20).map { activity(-$0, load: 60) })
        let output = try await GetFitnessMetricsTool().run(.init(from: "2025-12-10", to: "2025-12-20"), context: context)
        #expect(output.resolution == "daily" && output.rows.count == 11)
        #expect(output.rows.first?.day == "2025-12-10" && output.rows.last?.day == "2025-12-20")
        let expected = DefaultSeriesEngine().metrics(
            activities: try await context.stores.activityStore.activities(in: day(-400)...day(1)), plans: [], workouts: [], races: [],
            athlete: context.athlete, today: context.today)
        let last = try #require(expected.last { ToolDay.string($0.day, in: .gmt) == "2025-12-20" })
        #expect(abs((output.rows.last?.ctl ?? 0) - last.ctl) < 1e-9 && abs((output.rows.last?.tsb ?? 0) - last.tsb) < 1e-9)
        #expect(output.definitions.contains { $0.contains("CTL") })
    }

    @Test("a long range is weekly: a week's load is the sum of its days and CTL is the value at its end")
    func weeklyFitness() async throws {
        let (context, _) = try await makeContext(activities: (1...100).map { activity(-$0, load: 40) })
        let output = try await GetFitnessMetricsTool().run(.init(from: "2025-09-29", to: "2025-12-14"), context: context)
        #expect(output.resolution == "weekly")
        let week = try #require(output.rows.first { $0.day == "2025-12-08" })
        #expect(abs(week.load - 7 * 40) < 1e-9)
        #expect(output.rows.map(\.day) == output.rows.map(\.day).sorted())
        let daily = try await GetFitnessMetricsTool().run(.init(from: "2025-12-08", to: "2025-12-14", resolution: "daily"), context: context)
        #expect(abs((daily.rows.last?.ctl ?? 0) - week.ctl) < 1e-9)
    }

    @Test("a week of rest has no monotony rather than a value that cannot be written as JSON")
    func restWeek() async throws {
        let (context, _) = try await makeContext(activities: [activity(-60)])
        let output = try await GetFitnessMetricsTool().run(.init(from: "2025-12-01", to: "2025-12-07", resolution: "daily"), context: context)
        #expect(output.rows.count == 7)
        #expect(output.rows.contains { $0.monotony == nil })
        _ = try JSONEncoder().encode(output)
    }

    @Test("a range over two years or an unknown resolution is refused")
    func fitnessErrors() async throws {
        let (context, _) = try await makeContext()
        let tool = GetFitnessMetricsTool()
        await #expect(throws: GetFitnessMetricsTool.RangeTooLong.self) { try await tool.run(.init(from: "2020-01-01", to: "2025-12-20"), context: context) }
        await #expect(throws: GetFitnessMetricsTool.UnknownResolution.self) {
            try await tool.run(.init(from: "2025-12-01", to: "2025-12-20", resolution: "hourly"), context: context)
        }
    }

    @Test("the read tools are registered, none is mutating, and dispatch works from JSON")
    func registry() async throws {
        let registry = ToolRegistry.trainingReadTools()
        let schemas = registry.schemas()
        #expect(schemas.map(\.name).contains("list_activities") && schemas.count >= 3)
        #expect(schemas.allSatisfy { !$0.isMutating })
        let (context, _) = try await makeContext(activities: [activity(-2)])
        let data = try await registry.dispatch(
            name: "list_activities", argumentsJSON: Data(#"{"from":"2025-12-01","to":"2025-12-20"}"#.utf8), context: context)
        let output = try JSONDecoder().decode(ListActivitiesTool.Output.self, from: data)
        #expect(output.matched == 1)
    }

    @Test("a range wholly in the past does not trap, and says when the series stops short of it")
    func pastRange() async throws {
        let (context, _) = try await makeContext(activities: [activity(-30)])
        let past = try await GetFitnessMetricsTool().run(.init(from: "2020-01-01", to: "2020-02-01"), context: context)
        #expect(past.rows.isEmpty && !past.notes.isEmpty)
        let short = try await GetFitnessMetricsTool().run(.init(from: "2025-11-01", to: "2026-03-01", resolution: "daily"), context: context)
        #expect(short.notes.contains { $0.contains("series ends") })
    }

    @Test("a weekly row says how many of its days are in the range, and the first week may start before from")
    func partialWeek() async throws {
        let (context, _) = try await makeContext(activities: (1...60).map { activity(-$0, load: 40) })
        // 2025-12-10 is a Wednesday: the week of Monday 2025-12-08 is partial, as is the last one ending Saturday the 20th.
        let output = try await GetFitnessMetricsTool().run(.init(from: "2025-12-10", to: "2025-12-20", resolution: "weekly"), context: context)
        #expect(output.rows.first?.day == "2025-12-08" && output.rows.first?.daysIncluded == 5)
        #expect(output.rows.last?.daysIncluded == 6)
        #expect(output.rows.first.map { abs($0.load - 5 * 40) < 1e-9 } == true)
    }

    @Test("an athlete in another time zone sees days in their own zone")
    func timeZone() async throws {
        let store = InMemoryStore()
        var athlete = AthleteProfile.fixture()
        athlete.timeZone = TimeZone(identifier: "Pacific/Auckland")!  // UTC+13 in December
        try await store.save(athlete)
        // 20:00 UTC on the 19th is 09:00 on the 20th in Auckland.
        let late = Activity(source: .manual, sport: .running, start: day(-1, hour: 20), duration: 3_000)
        try await store.upsert([late])
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store, athleteStore: store)
        let context = ToolContext(stores: stores, sandbox: try await PlanSandbox(snapshotOf: stores), today: today, athlete: athlete)
        let output = try await ListActivitiesTool().run(.init(from: "2025-12-20", to: "2025-12-20"), context: context)
        #expect(output.activities.map(\.date) == ["2025-12-20"])
        #expect(try await GetAthleteProfileTool().run(NoToolInput(), context: context).timeZone == "Pacific/Auckland")
    }

    @Test("zone methods and load methods have stable names")
    func names() {
        #expect(ToolNames.zoneMethod(.karvonen) == "heart_rate_reserve")
        #expect(ToolNames.loadMethod(.exponentialTRIMP) == "trimp_from_heart_rate")
    }
}
