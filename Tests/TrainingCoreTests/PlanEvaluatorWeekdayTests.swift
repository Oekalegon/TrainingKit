import Foundation
import Testing
@testable import TrainingCore

@Suite("The weekday preference rule (KIT-36)")
struct PlanEvaluatorWeekdayTests {
    /// Monday 2026-01-05, at noon UTC.
    private let monday = Date(timeIntervalSince1970: 1_767_614_400)

    private func day(_ offset: Int) -> Date { monday.addingTimeInterval(Double(offset) * 86_400) }

    private var athlete: AthleteProfile {
        var athlete = AthleteProfile.fixture()
        athlete.timeZone = TimeZone(identifier: "UTC")!
        // Monday: easy, one run, no long run fits. Tuesday: intervals. Sunday: the long run.
        athlete.runAvailability = RunAvailability(
            slots: [.monday: [.morning], .tuesday: [.morning], .sunday: [.morning]],
            slotOptions: [.monday: [.morning: SlotOptions(longRunPossible: false)]],
            dayRunTypes: [.monday: [.easy], .tuesday: [.interval], .sunday: [.long]])
        return athlete
    }

    private func workout(_ type: SessionType?, sport: Sport = .running) -> StructuredWorkout {
        StructuredWorkout(name: "Run", sport: sport, blocks: [], sessionType: type)
    }

    private func findings(_ runs: [(Int, StructuredWorkout)], athlete: AthleteProfile? = nil, completed: Bool = false) -> [PlanFinding] {
        PlanEvaluator().weekdayFindings(
            plans: runs.map { PlannedActivity(workoutID: $0.1.id, date: day($0.0), completedActivityID: completed ? UUID() : nil) },
            workouts: runs.map(\.1), athlete: athlete ?? self.athlete, from: monday)
    }

    @Test("runs that fit their day, races and other sports are not findings")
    func fitting() {
        let runs = [(0, workout(.easy)), (1, workout(.interval)), (6, workout(.long)), (2, workout(.race)), (3, workout(.easy, sport: .cycling))]
        #expect(findings(runs).isEmpty)
    }

    @Test("a run on an unavailable day, a type the day doesn't allow, and too many runs are each a warning")
    func breaches() {
        let found = findings([(2, workout(.easy)), (0, workout(.interval)), (0, workout(.tempo))])
        #expect(found.map(\.subject) == ["runType.interval", "runsPerDay", "unavailableDay"])
        #expect(found.allSatisfy { $0.rule == .weekdayPreference && $0.severity == .warning })
        #expect(found[1].value == 2 && found[1].threshold == 1)
    }

    @Test("a long run needs a day that names it and a part it fits in")
    func longRun() {
        #expect(findings([(0, workout(.long))]).map(\.subject) == ["longRunPart", "runType.long"])
        #expect(findings([(1, workout(.long))]).map(\.subject) == ["runType.long"])
    }

    @Test("earlier days, completed runs' types and an athlete with nothing set are not judged")
    func notJudged() {
        #expect(findings([(-5, workout(.interval))]).isEmpty)
        #expect(findings([(0, workout(.interval))], completed: true).isEmpty)
        var unset = athlete
        unset.runAvailability = RunAvailability()
        #expect(findings([(2, workout(.easy))], athlete: unset).isEmpty)
    }
}
