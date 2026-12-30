import Foundation

/// The performance tests of one micro, each in the place of a session.
struct MicroTests: Hashable {
    /// Takes the place of the micro's first hard session that no other test has.
    var maxHeartRate: WorkoutTemplate?
    /// Takes the place of the micro's last hard session.
    var hard: WorkoutTemplate?
    /// Takes the place of the micro's last long run.
    var drift: WorkoutTemplate?
    /// The last day a test may be on.
    var lastDay: Date = .distantFuture

    /// Which of `runs` (in date order) each test takes the place of. A test with no run to take, because
    /// there is none of its kind, it is eased, or it is after ``lastDay``, is left out.
    func placed(
        in runs: [DayAssignment], hardTypes: Set<RunType>, isEased: (DayAssignment) -> Bool
    ) -> [DayAssignment: WorkoutTemplate] {
        var result: [DayAssignment: WorkoutTemplate] = [:]
        let open = runs.filter { $0.day <= lastDay && !isEased($0) }
        var openHard = open.filter { hardTypes.contains($0.runType) }
        if let hard, let run = openHard.popLast() { result[run] = hard }
        if let maxHeartRate, let run = openHard.first { result[run] = maxHeartRate }
        if let drift, let run = open.last(where: { $0.runType == .long }) { result[run] = drift }
        return result
    }
}

/// When a plan tests, and with what (TRN-59): the hard tests of ``PerformanceTestOptions`` in turn at the
/// end of each recovery micro, with a drift run beside them.
///
/// A recovery micro is no test point when a secondary race is in it, in the micro before it (the micro
/// recovers from the race) or within ``daysClearOfOtherRace`` days after it. No test is in the last
/// ``daysClearOfTargetRace`` days before the target race, and a taper micro is never a test point.
struct PerformanceTestSchedule {
    /// The days before the target race with no test.
    static let daysClearOfTargetRace = 21
    /// The days before a secondary race with no test.
    static let daysClearOfOtherRace = 7
    /// Up to this distance the race is tested with a time trial: 5 to 10 km.
    static let longestShortRaceMeters = 10_500.0
    /// Up to this distance the time trial is 3 km, above it 5 km.
    static let longestThreeKilometerRaceMeters = 7_500.0

    let includesMaxHeartRateTest: Bool
    private let testsByMicro: [Int: MicroTests]
    private let lastDay: Date
    private let micros: [Microcycle]
    private let secondaryDays: [Date]
    private let calendar: Calendar

    /// - Parameters:
    ///   - options: The tests asked for.
    ///   - micros: The micros of the plan in date order, as laid out from the races.
    ///   - targetRace: The race the plan builds towards, which decides the tests.
    ///   - otherRaces: The other races; only the secondary ones keep tests away.
    ///   - calendar: The athlete's calendar.
    init(options: PerformanceTestOptions, micros: [Microcycle], targetRace: Race, otherRaces: [Race], calendar: Calendar) {
        includesMaxHeartRateTest = options.includesMaxHeartRateTest
        let raceDay = calendar.startOfDay(for: targetRace.date)
        let lastDay = calendar.date(byAdding: .day, value: -(Self.daysClearOfTargetRace + 1), to: raceDay) ?? .distantPast
        self.lastDay = lastDay
        let secondaryDays = otherRaces.filter { $0.priority == .secondary }.map { calendar.startOfDay(for: $0.date) }
        self.micros = micros
        self.secondaryDays = secondaryDays
        self.calendar = calendar
        let points = micros.indices.filter { index in
            micros[index].loadRole == .recovery && micros[index].dateRange.lowerBound <= lastDay
                && Self.isClear(index, of: micros, secondaryDays: secondaryDays, calendar: calendar)
        }
        let (hard, drift) = Self.templates(for: targetRace)
        testsByMicro = Dictionary(uniqueKeysWithValues: points.enumerated().map { turn, index in
            (index, MicroTests(hard: hard[turn % hard.count], drift: drift, lastDay: lastDay))
        })
    }

    /// Whether no secondary race keeps tests out of the micro at `index`: none in it, in the micro before
    /// it or within ``daysClearOfOtherRace`` days after it.
    private static func isClear(_ index: Int, of micros: [Microcycle], secondaryDays: [Date], calendar: Calendar) -> Bool {
        let micro = micros[index]
        let from = micros[max(index - 1, 0)].dateRange.lowerBound
        let to = calendar.date(byAdding: .day, value: daysClearOfOtherRace, to: micro.dateRange.upperBound)
            ?? micro.dateRange.upperBound
        return !secondaryDays.contains { $0 >= from && $0 <= to }
    }

    /// Whether the maximum heart rate test may go in the micro at `index`: not a taper, and as clear of
    /// secondary races as a test point.
    func allowsMaxHeartRateTest(inMicro index: Int) -> Bool {
        includesMaxHeartRateTest && micros[index].loadRole != .taper
            && Self.isClear(index, of: micros, secondaryDays: secondaryDays, calendar: calendar)
    }

    /// The tests of the micro at `index`, none when it is no test point. The maximum heart rate test is
    /// the caller's to add, as it goes in the first micro that may have it and has a hard session for it.
    func tests(forMicro index: Int) -> MicroTests {
        testsByMicro[index] ?? MicroTests(lastDay: lastDay)
    }

    /// The hard tests, in the order they take turns, and the drift run for `race`.
    static func templates(for race: Race) -> (hard: [WorkoutTemplate], drift: WorkoutTemplate?) {
        if race.isTrail || race.isUltra {
            return ([BuiltInWorkoutTemplates.climbTimeTrial, BuiltInWorkoutTemplates.lthrTest], driftRun(minutes: race.isUltra ? 90 : 60))
        }
        if race.distanceMeters <= longestShortRaceMeters {
            let timeTrial = race.distanceMeters <= longestThreeKilometerRaceMeters
                ? BuiltInWorkoutTemplates.timeTrial3K : BuiltInWorkoutTemplates.timeTrial5K
            return ([timeTrial, BuiltInWorkoutTemplates.lthrTest], nil)
        }
        return ([BuiltInWorkoutTemplates.lthrTest], driftRun(minutes: 60))
    }

    /// The drift run with `minutes` of steady running as its default, under the built-in template's id, so
    /// that its results and default course are the built-in one's.
    private static func driftRun(minutes: Double) -> WorkoutTemplate {
        var template = BuiltInWorkoutTemplates.driftRun
        if let index = template.parameters.firstIndex(where: { $0.key == "duration" }) {
            template.parameters[index].defaultValue = minutes * 60
        }
        return template
    }
}
