import Foundation
import Testing
@testable import TrainingCore

/// Finding a run's fast stretches from its grade-adjusted speed, and what the performed classifier does with them (IOS-183).
///
/// A run here is a list of stretches, each with a speed (m/s as run), a grade and the effort heart rate follows (bpm), sampled
/// every second so the speed and the altitude are exact. Zones of the fixture athlete: Z2 134–148, Z3 148–162, Z4 162–176.
@Suite("Pace bouts (IOS-183)")
struct PaceBoutTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let athlete = AthleteProfile.fixture()
    private let detector = PaceBoutDetector()

    private struct Stretch {
        var seconds: Double
        var speed: Double
        var grade = 0.0
        var bpm = 140.0
    }

    private func run(_ stretches: [Stretch], altitude: Bool = true, sport: Sport = .running, speed: Bool = true) -> Activity {
        var speeds: [SpeedSample] = []
        var elevation: [ElevationSample] = []
        var second = 0
        var height = 100.0
        for stretch in stretches {
            for _ in 0..<Int(stretch.seconds) {
                let time = start.addingTimeInterval(Double(second))
                speeds.append(SpeedSample(time: time, metersPerSecond: stretch.speed))
                elevation.append(ElevationSample(time: time, meters: height))
                height += stretch.grade * stretch.speed
                second += 1
            }
        }
        let profile = stretches.map { (seconds: $0.seconds, bpm: $0.bpm) }
        return Activity(
            source: .testing, sport: sport, start: start, duration: Double(second),
            heartRate: SimulatedHeartRate.samples(profile, start: start),
            speed: speed ? speeds : [], elevationSamples: altitude ? elevation : nil
        )
    }

    /// The speed that costs as much on `grade` as `flatSpeed` does on the flat.
    private func speed(forFlat flatSpeed: Double, atGrade grade: Double) -> Double {
        flatSpeed / StandardGradeCostModel().costFactor(atGrade: grade)
    }

    /// A warm-up, `count` reps with a recovery after each, and a cool-down; the reps at `repSpeed` and `repBPM`.
    private func intervals(
        count: Int, repSeconds: Double, repSpeed: Double, repGrade: Double = 0, repBPM: Double, recoverySeconds: Double = 90
    ) -> [Stretch] {
        var stretches = [Stretch(seconds: 600, speed: 3.0, bpm: 140)]
        for _ in 0..<count {
            stretches.append(Stretch(seconds: repSeconds, speed: repSpeed, grade: repGrade, bpm: repBPM))
            stretches.append(Stretch(seconds: recoverySeconds, speed: 2.4, bpm: 130))
        }
        stretches.append(Stretch(seconds: 600, speed: 3.0, bpm: 140))
        return stretches
    }

    // MARK: - The detector

    @Test("a steady run has no bouts")
    func steadyRun() {
        #expect(detector.bouts(in: run([Stretch(seconds: 1800, speed: 3.0)])).isEmpty)
    }

    @Test("each fast rep of an interval session is a bout, about as long as the rep")
    func repsAreBouts() {
        let bouts = detector.bouts(in: run(intervals(count: 6, repSeconds: 120, repSpeed: 4.2, repBPM: 170)))
        #expect(bouts.count == 6)
        for bout in bouts {
            #expect(abs(bout.duration - 120) <= 30)
            #expect(bout.speed > 3.8)
        }
        // The first rep starts after the 600 s warm-up.
        #expect(abs((bouts.first?.start ?? 0) - 600) <= 20)
    }

    @Test("a run without altitude is judged on its plain speed")
    func withoutAltitude() {
        let bouts = detector.bouts(in: run(intervals(count: 4, repSeconds: 90, repSpeed: 4.2, repBPM: 170), altitude: false))
        #expect(bouts.count == 4)
    }

    @Test("a hilly run at an even effort has no bouts, though its raw speed swings with every hill")
    func rollingTerrainIsNotBouts() {
        // 90 s climbs and descents at a constant effort: 3.0 m/s on the flat, slower up and faster down.
        var stretches: [Stretch] = []
        for _ in 0..<12 {
            stretches.append(Stretch(seconds: 90, speed: speed(forFlat: 3.0, atGrade: 0.07), grade: 0.07))
            stretches.append(Stretch(seconds: 90, speed: speed(forFlat: 3.0, atGrade: -0.07), grade: -0.07))
        }
        let rolling = run(stretches)
        #expect(detector.bouts(in: rolling).isEmpty)

        // The same speeds with the altitude dropped read as a fartlek: the descents are "fast". The altitude is what removes them.
        #expect(!detector.bouts(in: run(stretches, altitude: false)).isEmpty)
    }

    @Test("hill reps are bouts although they are no faster than the easy running: it is their grade-adjusted speed that is")
    func hillRepsAreBouts() {
        // Reps up a 7 % hill at 3.0 m/s, the speed of the easy flat running between them.
        let hill = intervals(count: 6, repSeconds: 90, repSpeed: 3.0, repGrade: 0.07, repBPM: 170)
        #expect(detector.bouts(in: run(hill)).count == 6)
        #expect(detector.bouts(in: run(hill, altitude: false)).isEmpty)
    }

    @Test("the bouts' speed follows the grade-cost curve given (IOS-189)")
    func boutSpeedFollowsCurve() throws {
        let hill = intervals(count: 6, repSeconds: 90, repSpeed: 3.0, repGrade: 0.07, repBPM: 170)
        let activity = run(hill)
        let standard = try #require(detector.bouts(in: activity).first)
        let costly = try #require(detector.bouts(in: activity, gradeModel: PersonalGradeCostModel(uphillScale: 1.2)).first)
        let cheap = try #require(detector.bouts(in: activity, gradeModel: PersonalGradeCostModel(uphillScale: 0.8)).first)
        #expect(costly.speed > standard.speed && standard.speed > cheap.speed)
    }

    @Test("other sports, runs without a speed stream and a standing-still run have no bouts")
    func nothingToFind() {
        let reps = intervals(count: 4, repSeconds: 120, repSpeed: 4.2, repBPM: 170)
        #expect(detector.bouts(in: run(reps, sport: .cycling)).isEmpty)
        #expect(detector.bouts(in: run(reps, speed: false)).isEmpty)
        #expect(detector.bouts(in: run([Stretch(seconds: 600, speed: 0)])).isEmpty)
    }

    @Test("a pause is not a bout, and the speed stops counting while the athlete stands")
    func pauseIsNotABout() {
        var stretches = [Stretch(seconds: 600, speed: 3.0)]
        stretches.append(Stretch(seconds: 120, speed: 0))
        stretches.append(Stretch(seconds: 600, speed: 3.0))
        #expect(detector.bouts(in: run(stretches)).isEmpty)
    }

    @Test("settings that aren't numbers fall back to the defaults")
    func invalidSettings() {
        let broken = PaceBoutDetector(
            smoothingSeconds: .nan, minimumBoutSeconds: .infinity, baselinePercentile: .nan, minimumSpeedGain: .nan,
            minimumMovingSpeed: .nan)
        let reps = run(intervals(count: 3, repSeconds: 120, repSpeed: 4.2, repBPM: 170))
        #expect(broken.bouts(in: reps) == detector.bouts(in: reps))
    }

    // MARK: - In the classifier

    @Test("short hard reps the heart-rate debounce drops count when the pace finds them and the heart rate corroborates")
    func shortRepsCount() throws {
        // Twelve 40 s reps at zone 4: each is shorter than the 60 s a heart-rate excursion must last.
        let session = run(intervals(count: 12, repSeconds: 40, repSpeed: 4.4, repBPM: 180, recoverySeconds: 80))
        let hrOnly = PerformedIntensityClassifier(paceBouts: PaceBoutDetector(minimumSpeedGain: 100))
        let withPace = try #require(PerformedIntensityClassifier().assess(session, athlete: athlete))
        let without = try #require(hrOnly.assess(session, athlete: athlete))
        #expect(withPace.hardSeconds > without.hardSeconds)
        #expect(withPace.category >= without.category)
        #expect(withPace.category == .high)
    }

    @Test("a bout the heart rate doesn't corroborate counts for nothing")
    func uncorroboratedBouts() throws {
        // Fast reps with an easy heart rate (zone 2): a downhill, a tailwind, a sprint finish of no effort.
        let session = run(intervals(count: 8, repSeconds: 90, repSpeed: 4.2, repBPM: 140))
        let result = try #require(PerformedIntensityClassifier().assess(session, athlete: athlete))
        #expect(result.hardSeconds == 0)
        #expect(result.category <= .low)
        #expect(result.confidence == .medium)
    }

    @Test("pace never lowers a category: a hard effort at a slow pace stays hard")
    func slowHardEffortStaysHard() throws {
        // Heart rate in zone 4 for 20 minutes on a hill so steep the pace is slow; no bouts are needed to count it.
        let session = run([Stretch(seconds: 600, speed: 3.0), Stretch(seconds: 1200, speed: 1.8, grade: 0.15, bpm: 170)])
        let result = try #require(PerformedIntensityClassifier().assess(session, athlete: athlete))
        #expect(result.category == .high)
    }

    @Test("bouts that carry most of the credited effort lift the confidence to high")
    func corroborationLiftsConfidence() throws {
        let session = run(intervals(count: 6, repSeconds: 150, repSpeed: 4.2, repBPM: 172))
        let result = try #require(PerformedIntensityClassifier().assess(session, athlete: athlete))
        #expect(result.category == .high)
        #expect(result.confidence == .high)

        let noSpeed = run(intervals(count: 6, repSeconds: 150, repSpeed: 4.2, repBPM: 172), speed: false)
        let hrOnly = try #require(PerformedIntensityClassifier().assess(noSpeed, athlete: athlete))
        #expect(hrOnly.confidence == .medium)
    }

    // MARK: - Short reps with short rest (IOS-183)

    /// A warm-up, `count` reps of `repSeconds` each followed by `restSeconds`, and a cool-down.
    private func shortReps(count: Int, repSeconds: Double, restSeconds: Double, repBPM: Double = 185) -> [Stretch] {
        intervals(count: count, repSeconds: repSeconds, repSpeed: 4.8, repBPM: repBPM, recoverySeconds: restSeconds)
    }

    @Test("reps with a short rest between them make one set, reps with a long rest make a set each")
    func setsJoinShortRecoveries() {
        let tight = detector.sets(in: run(shortReps(count: 10, repSeconds: 20, restSeconds: 20)))
        #expect(tight.count == 1)
        #expect(tight.first?.boutCount == 10)
        #expect(abs((tight.first?.duration ?? 0) - 380) <= 30)

        let spaced = detector.sets(in: run(shortReps(count: 6, repSeconds: 20, restSeconds: 90)))
        #expect(spaced.count == 6)
    }

    @Test("10 x 20 s with 20 s rest is a hard day")
    func shortRepsShortRestIsHard() throws {
        let session = run(shortReps(count: 10, repSeconds: 20, restSeconds: 20))
        let result = try #require(PerformedIntensityClassifier().assess(session, athlete: athlete))
        #expect(result.category == .high)

        // Without the speed stream the heart rate alone, which can't resolve 20 s reps, reads it lower.
        let hrOnly = try #require(PerformedIntensityClassifier().assess(run(shortReps(count: 10, repSeconds: 20, restSeconds: 20), speed: false), athlete: athlete))
        #expect(hrOnly.category < .high)
    }

    @Test("8 s sprints with 5 minutes of rest are an easy day, and so are 20 s reps with long rests")
    func sprintsWithLongRestAreEasy() throws {
        let sprints = run(shortReps(count: 6, repSeconds: 8, restSeconds: 300))
        // The jogged warm-up and cool-down are faster than the walked recoveries, so they stand out; the sprints don't.
        #expect(detector.bouts(in: sprints).allSatisfy { $0.duration > 300 })
        let result = try #require(PerformedIntensityClassifier().assess(sprints, athlete: athlete))
        #expect(result.category <= .low)

        let spaced = try #require(PerformedIntensityClassifier().assess(run(shortReps(count: 6, repSeconds: 20, restSeconds: 300)), athlete: athlete))
        #expect(spaced.category <= .low)
    }

    @Test("a steady run whose speed wobbles a few percent has no bouts")
    func noisySteadyRun() {
        var stretches: [Stretch] = []
        for index in 0..<720 {
            stretches.append(Stretch(seconds: 5, speed: 3.0 + 0.09 * sin(Double(index) * 1.3), bpm: 155))
        }
        #expect(detector.bouts(in: run(stretches)).isEmpty)
    }

    @Test("a set of long bouts is judged by its median zone, so brief zone 4 excursions don't make all of it hard")
    func longSetUsesMedian() throws {
        // Six 90 s reps with 20 s rest (one set of 660 s), the last third of it at zone 4 and the rest at zone 3.
        var stretches = [Stretch(seconds: 600, speed: 3.0, bpm: 140)]
        for rep in 0..<6 {
            stretches.append(Stretch(seconds: 90, speed: 4.2, bpm: rep < 4 ? 155 : 172))
            stretches.append(Stretch(seconds: 20, speed: 2.4, bpm: 130))
        }
        stretches.append(Stretch(seconds: 600, speed: 3.0, bpm: 140))
        let session = run(stretches)
        #expect(detector.sets(in: session).count == 1)
        let result = try #require(PerformedIntensityClassifier().assess(session, athlete: athlete))
        #expect(result.category < .high)
    }
}
