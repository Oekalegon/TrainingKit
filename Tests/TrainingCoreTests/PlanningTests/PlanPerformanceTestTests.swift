import Foundation
import Testing
@testable import TrainingCore

@Suite("PlanGenerator performance tests")
struct PlanPerformanceTestTests {
    private let athlete = AthleteProfile.fixture()
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// A Monday, midnight UTC.
    private var monday: Date { calendar.date(from: DateComponents(year: 2026, month: 10, day: 26))! }

    private func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: monday)! }

    private let macro = MacroTemplate(name: "Triphasic", mesoBlocks: [
        .init(phase: .base, microCount: 3), .init(phase: .structural, microCount: 6),
        .init(phase: .specific, microCount: 6), .init(phase: .taper, microCount: 1),
    ])

    private func race(distance: Double = Race.marathonDistanceMeters, isTrail: Bool = false) -> Race {
        Race(name: "Race", date: day(16 * 7 - 1), priority: .primary, distanceMeters: distance, isTrail: isTrail)
    }

    private func request(race: Race, tests: PerformanceTestOptions?, others: [Race] = []) -> PlanRequest {
        var availability = RunAvailability()
        for weekday in [Weekday.tuesday, .thursday, .sunday] { availability[weekday] = [.morning] }
        var request = PlanRequest(
            targetRace: race, otherRaces: others, paradigm: .triphasic, macro: macro, meso: .threeToOne,
            preferences: PlanPreferences(runAvailability: availability), athlete: athlete, today: monday, start: monday,
            templates: BuiltInWorkoutTemplates.all,
            startingVolume: VolumeTarget(measure: .durationSeconds, amount: 10_800)!,
            peakVolume: VolumeTarget(measure: .durationSeconds, amount: 18_000)!,
            performanceTests: tests
        )
        request.leadTimeCompromiser = LeadTimeCompromiser(minimumBaseDays: 0)
        return request
    }

    /// The tests of the plan, in date order.
    private func tests(in candidate: PlanCandidate) -> [(date: Date, purpose: WorkoutPurpose, workout: StructuredWorkout)] {
        let workouts = Dictionary(uniqueKeysWithValues: candidate.workouts.map { ($0.id, $0) })
        return candidate.plannedActivities.compactMap { plan in
            guard let workout = workouts[plan.workoutID], workout.purpose != .general else { return nil }
            return (plan.date, workout.purpose, workout)
        }
    }

    private func candidate(_ request: PlanRequest) async throws -> PlanCandidate {
        try await PlanGenerator(request: request).candidate(levers: .none, today: monday)
    }

    private func recoveryMicros(_ candidate: PlanCandidate) -> [TrainingCycle] {
        candidate.cycles.filter { $0.level == .micro && $0.loadRole == .recovery }
    }

    @Test("no tests are planned unless asked for")
    func noneByDefault() async throws {
        #expect(tests(in: try await candidate(request(race: race(), tests: nil))).isEmpty)
    }

    @Test("a road marathon gets a threshold test and a 60-minute drift run at each test point")
    func roadMarathon() async throws {
        let plan = try await candidate(request(race: race(), tests: PerformanceTestOptions()))
        let found = tests(in: plan)
        let lastDay = day(16 * 7 - 1 - 22)
        let points = recoveryMicros(plan).filter { $0.dateRange.upperBound <= lastDay }
        #expect(points.count >= 3)
        for micro in points {
            let inMicro = found.filter { micro.dateRange.contains($0.date) }
            #expect(Set(inMicro.map(\.purpose)) == [.lthrTest, .driftRun])
        }
        #expect(found.allSatisfy { $0.date <= lastDay })
        #expect(found.allSatisfy { test in points.contains { $0.dateRange.contains(test.date) } })
        let drift = try #require(found.first { $0.purpose == .driftRun })
        #expect(drift.workout.parameterValues?["duration"] == 3600)
        #expect(drift.workout.templateID == BuiltInWorkoutTemplates.driftRun.id)
    }

    @Test("a trail race alternates the climb time trial and the threshold test")
    func trailRace() async throws {
        let plan = try await candidate(request(race: race(distance: 30_000, isTrail: true), tests: PerformanceTestOptions()))
        let hard = tests(in: plan).map(\.purpose).filter { $0 != .driftRun }
        #expect(hard.count >= 3)
        #expect(Array(hard.prefix(3)) == [.climbTimeTrial, .lthrTest, .climbTimeTrial])
        #expect(tests(in: plan).contains { $0.purpose == .driftRun })
    }

    @Test("a 5 km race is tested with the 3 km time trial and without a drift run")
    func shortRace() async throws {
        let purposes = tests(in: try await candidate(request(race: race(distance: 5_000), tests: PerformanceTestOptions()))).map(\.purpose)
        #expect(Array(purposes.prefix(2)) == [.timeTrial3K, .lthrTest])
        #expect(!purposes.contains(.driftRun))
    }

    @Test("the tests and drift length follow the distance and the trail setting")
    func templates() {
        func purposes(_ meters: Double, trail: Bool = false) -> [WorkoutPurpose] {
            PerformanceTestSchedule.templates(for: race(distance: meters, isTrail: trail)).hard.map(\.purpose)
        }
        #expect(purposes(7_500) == [.timeTrial3K, .lthrTest])
        #expect(purposes(10_000) == [.timeTrial5K, .lthrTest])
        #expect(purposes(10_500) == [.timeTrial5K, .lthrTest])
        #expect(purposes(21_097) == [.lthrTest])
        #expect(purposes(10_000, trail: true) == [.climbTimeTrial, .lthrTest])
        #expect(purposes(100_000) == [.climbTimeTrial, .lthrTest])
        let ultraDrift = PerformanceTestSchedule.templates(for: race(distance: 100_000)).drift
        #expect(ultraDrift?.parameters.first?.defaultValue == 5_400)
    }

    @Test("the plan starts with the maximum heart rate test when asked")
    func maxHeartRate() async throws {
        let plan = try await candidate(request(race: race(), tests: PerformanceTestOptions(includesMaxHeartRateTest: true)))
        let found = tests(in: plan)
        #expect(found.filter { $0.purpose == .maxHRTest }.count == 1)
        let first = try #require(found.first)
        #expect(first.purpose == .maxHRTest && first.date < day(7))
    }

    @Test("the maximum heart rate test waits until a secondary race is past")
    func maxHeartRateAfterSecondaryRace() async throws {
        let other = Race(name: "Other", date: day(5), priority: .secondary, distanceMeters: 10_000)
        let options = PerformanceTestOptions(includesMaxHeartRateTest: true)
        let plan = try await candidate(request(race: race(), tests: options, others: [other]))
        let test = try #require(tests(in: plan).first { $0.purpose == .maxHRTest })
        #expect(test.date >= day(14))
    }

    @Test("a test takes a session's place: the plan has as many runs as without tests")
    func takesAPlace() async throws {
        let with = try await candidate(request(race: race(), tests: PerformanceTestOptions(includesMaxHeartRateTest: true)))
        let without = try await candidate(request(race: race(), tests: nil))
        #expect(with.plannedActivities.map(\.date) == without.plannedActivities.map(\.date))
    }

    @Test("a secondary race keeps the recovery micro after it free of tests")
    func secondaryRace() async throws {
        let free = try await candidate(request(race: race(), tests: PerformanceTestOptions()))
        let first = try #require(recoveryMicros(free).first)
        let other = Race(name: "Other", date: first.dateRange.lowerBound, priority: .secondary, distanceMeters: 10_000)
        let plan = try await candidate(request(race: race(), tests: PerformanceTestOptions(), others: [other]))
        #expect(!tests(in: plan).contains { first.dateRange.contains($0.date) })
    }

    @Test("an eased test day passes its test to the micro's other hard session; with all eased it says so")
    func easedDays() async throws {
        let request = request(race: race(), tests: PerformanceTestOptions())
        let planned = try await candidate(request)
        let test = try #require(tests(in: planned).first { $0.purpose == .lthrTest })
        let micro = try #require(recoveryMicros(planned).first { $0.dateRange.contains(test.date) })
        let generator = PlanGenerator(request: request)

        let moved = try await generator.candidate(levers: PlanLevers(easedDays: [test.date]), today: monday)
        #expect(!tests(in: moved).contains { $0.date == test.date && $0.purpose == .lthrTest })
        #expect(tests(in: moved).contains { micro.dateRange.contains($0.date) && $0.purpose == .lthrTest })

        let days = Set(planned.plannedActivities.map(\.date).filter { micro.dateRange.contains($0) })
        let eased = try await generator.candidate(levers: PlanLevers(easedDays: days), today: monday)
        #expect(!tests(in: eased).contains { micro.dateRange.contains($0.date) })
        #expect(eased.compromises.contains(.testNotPlaced(microStart: micro.dateRange.lowerBound, .lthrTest)))
        #expect(eased.compromises.contains(.testNotPlaced(microStart: micro.dateRange.lowerBound, .driftRun)))
    }

    @Test("a race stored without the trail setting is a road race, and the setting round-trips")
    func trailCoding() throws {
        let trail = race(isTrail: true)
        let data = try JSONEncoder().encode(trail)
        #expect(try JSONDecoder().decode(Race.self, from: data).isTrail)
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["isTrail"] = nil
        let old = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(Race.self, from: old).isTrail == false)
    }
}
