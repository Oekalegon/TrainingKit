import Foundation
import Testing

@testable import TrainingCore

@Suite("Form per cycle (KIT-30)")
struct CycleFormStatsTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = AthleteProfile.fixture().timeZone
        return calendar
    }

    private func day(_ offset: Int) -> Date {
        calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000)))!
    }

    private func metric(_ offset: Int, tsb: Double, warmingUp: Bool = false) -> FitnessMetrics {
        FitnessMetrics(
            day: day(offset), load: 0, ctl: 50, atl: 50 - tsb, tsb: tsb, monotony: 1, strain: 0, isProjected: false,
            isWarmingUp: warmingUp)
    }

    private func micro(_ role: MicroLoadRole, _ range: ClosedRange<Int>) -> TrainingCycle {
        TrainingCycle(level: .micro, phase: .build, loadRole: role, name: "M", dateRange: day(range.lowerBound)...day(range.upperBound))
    }

    private func stats(
        _ cycle: TrainingCycle, tsb: [Double], races: [Race] = [], warmingUp: Bool = false, guardrails: PlanGuardrails = PlanGuardrails()
    ) throws -> CycleFitness {
        let result = StatisticsCalculator().cycleStats(
            for: [cycle], metrics: tsb.enumerated().map { metric($0.offset, tsb: $0.element, warmingUp: warmingUp) }, activities: [],
            plans: [], workouts: [], races: races, athlete: AthleteProfile.fixture(), asOf: day(100), guardrails: guardrails)
        return try #require(result.first?.fitness)
    }

    @Test("mean, end and days in each zone, with the bounds in the upper zone")
    func summary() throws {
        let fitness = try stats(micro(.build, 0...5), tsb: [-31, -30, -10, 5, 25, -20])
        #expect(abs(fitness.meanTSB - (-61.0 / 6)) < 1e-9 && fitness.endTSB == -20 && fitness.minTSB == -31)
        #expect(fitness.daysInTSBZone == [.injuryRisk: 1, .training: 2, .recovery: 1, .race: 1, .detraining: 1])
    }

    @Test(
        "a micro matches when its last day is in the zone of its load role",
        arguments: [
            (MicroLoadRole.build, -20.0, true), (.build, -5, false), (.recovery, -5, true), (.recovery, -20, false),
            (.taper, 10, true), (.taper, -5, false),
        ])
    func match(role: MicroLoadRole, last: Double, matches: Bool) throws {
        let check = try #require(try stats(micro(role, 0...2), tsb: [0, 0, last]).formCheck)
        #expect(check.matches == matches && check.day == day(2) && check.tsb == last && check.aimedZone == role.targetTSBZone)
    }

    @Test("a taper with a race in it is judged on race day, a build micro is not")
    func raceDay() throws {
        let race = Race(name: "R", date: day(1).addingTimeInterval(36_000), priority: .primary, distanceMeters: 10_000)
        let taper = try #require(try stats(micro(.taper, 0...2), tsb: [-20, 10, -20], races: [race]).formCheck)
        #expect(taper.day == day(1) && taper.matches)
        let build = try #require(try stats(micro(.build, 0...2), tsb: [-20, 10, -20], races: [race]).formCheck)
        #expect(build.day == day(2) && build.matches)
    }

    @Test("no check while warming up, when the series stops short, or without a load role")
    func noCheck() throws {
        #expect(try stats(micro(.build, 0...2), tsb: [-20, -20, -20], warmingUp: true).formCheck == nil)
        #expect(try stats(micro(.build, 0...5), tsb: [-20, -20]).formCheck == nil)
        let meso = TrainingCycle(level: .meso, phase: .build, name: "Meso", dateRange: day(0)...day(2))
        #expect(try stats(meso, tsb: [-20, -20, -20]).formCheck == nil)
    }

    @Test("the guardrails move the race zone")
    func guardrails() throws {
        var guardrails = PlanGuardrails()
        guardrails.minTSBOnRaceDay = 15
        let check = try #require(try stats(micro(.taper, 0...0), tsb: [10], guardrails: guardrails).formCheck)
        #expect(check.reachedZone == .recovery && !check.matches)
    }
}
