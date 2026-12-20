import Foundation
import Testing
@testable import TrainingCore

/// A small deterministic generator, so the made-up runs are the same every time.
private struct Lcg {
    var state: UInt64
    mutating func next() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(state >> 11) / Double(1 << 53)
    }
    /// A roughly normal number (sum of twelve uniforms), mean 0, deviation 1.
    mutating func normal() -> Double { (0..<12).reduce(0) { sum, _ in sum + next() } - 6 }
}

/// Runs whose heart rate follows the model of ``GradeCostFitter`` with the given truth, on rolling ground.
private func runs(
    count: Int = 12, uphill: Double, downhill: Double, rise: Double = 35, fall: Double = 70, slope: Double = 28,
    drift: Double = 6, grades: [Double] = [-0.08, -0.05, 0, 0.02, 0.06, 0.09, 0, -0.06, 0.07], noise: Double = 1.5, seed: UInt64 = 7
) -> [GradeCostFitter.Run] {
    var random = Lcg(state: seed)
    let truth = PersonalGradeCostModel(uphillScale: uphill, downhillScale: downhill)
    let standard = StandardGradeCostModel()
    return (0..<count).map { _ in
        let flatEffort = 2.8 + 0.4 * random.next()
        let offset = 100 + 10 * random.normal()
        var steps: [GradeCostFitter.Step] = []
        var latent = 0.0
        var elapsed = 0.0
        for index in 0..<600 {
            elapsed += 5
            // A segment of four minutes at one grade, in a different order each run.
            let grade = grades[(index / 48 + Int(offset)) % grades.count]
            // A runner slows on a climb by the standard curve, and surges a little now and then.
            let surge = 1 + 0.12 * sin(Double(index) / 9)
            let speed = flatEffort / standard.costFactor(atGrade: grade) * surge
            let target = slope * speed * truth.costFactor(atGrade: grade) + offset + drift * elapsed / 3_600
            if index == 0 { latent = target }
            let tau = target >= latent ? rise : fall
            latent += (target - latent) * (1 - exp(-5 / tau))
            steps.append(GradeCostFitter.Step(
                elapsed: elapsed, duration: 5, speed: speed, grade: grade, heartRate: latent + noise * random.normal()))
        }
        return GradeCostFitter.Run(steps: steps)
    }
}

@Suite("Personal grade-cost curve (IOS-189)")
struct PersonalGradeCurveTests {
    @Test("a scale of one is the standard curve; the scales stretch the distance from the flat cost and are held to 0.8–1.2")
    func model() {
        let standard = StandardGradeCostModel()
        #expect(PersonalGradeCostModel().costFactor(atGrade: 0.08) == standard.costFactor(atGrade: 0.08))
        let climb = standard.costFactor(atGrade: 0.08)
        let descent = standard.costFactor(atGrade: -0.09)
        let personal = PersonalGradeCostModel(uphillScale: 1.1, downhillScale: 0.9)
        #expect(abs(personal.costFactor(atGrade: 0.08) - (1 + (climb - 1) * 1.1)) < 1e-12)
        #expect(abs(personal.costFactor(atGrade: -0.09) - (1 + (descent - 1) * 0.9)) < 1e-12)
        #expect(personal.costFactor(atGrade: 0) == 1)
        #expect(PersonalGradeCostModel(uphillScale: 5, downhillScale: -1).uphillScale == 1.2)
        #expect(PersonalGradeCostModel(uphillScale: 5, downhillScale: -1).downhillScale == 0.8)
        #expect(PersonalGradeCostModel(uphillScale: .nan).uphillScale == 1)
    }

    @Test("a runner who pays more for climbs is found out, and the fitted curve predicts held-back runs better")
    func recoversUphill() throws {
        let fit = try #require(GradeCostFitter().fit(runs: runs(uphill: 1.15, downhill: 1)))
        #expect(abs(fit.uphillScale - 1.15) < 0.06, "uphill \(fit.uphillScale)")
        #expect(fit.isBetter, "standard \(fit.standardError), personal \(fit.personalError)")
        #expect(abs(fit.riseSeconds - 35) < 15 && abs(fit.fallSeconds - 70) < 30, "lag \(fit.riseSeconds), \(fit.fallSeconds)")
    }

    @Test("a runner who saves less on descents is found out too, with the uphill scale left near one")
    func recoversDownhill() throws {
        for seed in [7, 11] as [UInt64] {
            let fit = try #require(GradeCostFitter().fit(runs: runs(uphill: 1, downhill: 0.85, seed: seed)))
            #expect(abs(fit.downhillScale - 0.85) < 0.07, "seed \(seed): downhill \(fit.downhillScale)")
            #expect(abs(fit.uphillScale - 1) < 0.06, "seed \(seed): uphill \(fit.uphillScale)")
            #expect(fit.isBetter, "seed \(seed): standard \(fit.standardError), personal \(fit.personalError)")
        }
    }

    @Test("a runner who follows the standard curve gets no better fit from the personal one")
    func standardRunner() throws {
        let fit = try #require(GradeCostFitter().fit(runs: runs(uphill: 1, downhill: 1)))
        #expect(!fit.isBetter, "standard \(fit.standardError), personal \(fit.personalError)")
        #expect(abs(fit.uphillScale - 1) < 0.06, "uphill \(fit.uphillScale)")
    }

    @Test("a scale that runs to the edge of its range is not trusted: the fit is never better")
    func atLimit() throws {
        let fit = try #require(GradeCostFitter().fit(runs: runs(uphill: 1.6, downhill: 1)))
        #expect(fit.uphillScale >= 1.195)
        #expect(fit.reachesLimit && !fit.isBetter)
        #expect(GradeCostFitRecord(date: .now, fit: fit).reachesLimit)
        #expect(!GradeCostFitter.isAtLimit(scale: 1.2, seconds: 100), "an unfitted scale is no finding")
    }

    @Test("without time on steep ground a scale stays one")
    func noSteepGround() throws {
        let fit = try #require(GradeCostFitter().fit(runs: runs(uphill: 1.15, downhill: 0.9, grades: [0, 0.01, -0.01, 0.02, 0])))
        #expect(fit.uphillScale == 1 && fit.downhillScale == 1)
        #expect(!fit.isBetter)
    }

    @Test("runs that never get past the warm-up give no fit, rather than a better one")
    func warmUpOnly() {
        let short = runs(uphill: 1.15, downhill: 1).map { GradeCostFitter.Run(steps: Array($0.steps.prefix(30))) }
        #expect(GradeCostFitter().fit(runs: short) == nil)
    }

    @Test("too few runs give no fit")
    func tooFew() {
        #expect(GradeCostFitter().fit(runs: runs(count: 3, uphill: 1.1, downhill: 1)) == nil)
    }
}

@Suite("Run steps from an activity (IOS-189)")
struct GradeCostRunStepsTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// A 10-minute run at 3 m/s: flat for 5 minutes, then a 6 % climb, with a heart-rate reading every 5 s.
    private func run(sport: Sport = .running, withHeartRate: Bool = true, withAltitude: Bool = true) -> Activity {
        var meters = 0.0
        var speed: [SpeedSample] = [], altitude: [ElevationSample] = [], heartRate: [HeartRateSample] = []
        for second in stride(from: 0, through: 600, by: 5) {
            let time = start.addingTimeInterval(Double(second))
            speed.append(SpeedSample(time: time, metersPerSecond: 3))
            altitude.append(ElevationSample(time: time, meters: 10 + (second > 300 ? 0.06 * 3 * Double(second - 300) : 0)))
            heartRate.append(HeartRateSample(time: time, bpm: 140 + Double(second) / 20))
            meters += 15
        }
        var activity = Activity(source: .healthKit(UUID()), sport: sport, start: start, duration: 600)
        activity.distanceMeters = meters
        activity.heartRate = withHeartRate ? heartRate : []
        activity.speed = speed
        activity.elevationSamples = withAltitude ? altitude : nil
        return activity
    }

    @Test("a run becomes five-second steps with its speed, grade and heart rate")
    func steps() throws {
        let result = try #require(GradeCostFitter.Run(activity: run()))
        #expect(result.steps.count >= 115 && result.steps.count <= 120)
        let flat = try #require(result.steps.first { $0.elapsed > 100 && $0.elapsed < 200 })
        let climb = try #require(result.steps.first { $0.elapsed > 400 && $0.elapsed < 500 })
        #expect(abs(flat.speed - 3) < 0.01 && abs(flat.grade) < 0.005)
        #expect(abs(climb.grade - 0.06) < 0.005)
        #expect(abs(climb.heartRate - (140 + (climb.elapsed - 2.5) / 20)) < 0.5)
        #expect(result.steepUphillSeconds > 250 && result.steepDownhillSeconds == 0)
    }

    @Test("a barometer wobble on flat ground is not steep ground in the fit's steps")
    func wobble() throws {
        var random = Lcg(state: 3)
        var activity = run()
        activity.elevationSamples = activity.speed.map { ElevationSample(time: $0.time, meters: 10 + 1.5 * random.normal()) }
        let result = try #require(GradeCostFitter.Run(activity: activity))
        let track = ElapsedDistanceTrack(speed: activity.speed, start: activity.start)
        let narrow = try #require(GradeSeries(elevation: activity.elevationSamples ?? [], start: activity.start, track: track))
        let narrowSteep = result.steps.filter { abs(narrow.grade(atElapsed: $0.elapsed - 2.5, distance: $0.elapsed * 3)) > GradeCostFitter.steepGrade }
        #expect(!narrowSteep.isEmpty, "the 50 m window reads the wobble as slope")
        #expect(result.steepUphillSeconds + result.steepDownhillSeconds <= 30, "steep \(result.steepUphillSeconds + result.steepDownhillSeconds) s")
    }

    @Test("only runs with heart rate and altitude give steps")
    func requirements() {
        #expect(GradeCostFitter.Run(activity: run(sport: .cycling)) == nil)
        #expect(GradeCostFitter.Run(activity: run(withHeartRate: false)) == nil)
        #expect(GradeCostFitter.Run(activity: run(withAltitude: false)) == nil)
    }
}

private func fit(_ date: Date, up: Double, down: Double = 1, better: Bool = true) -> GradeCostFitRecord {
    var fit = GradeCostFitRecord(
        date: date,
        fit: GradeCostFitter.Fit(
            uphillScale: up, downhillScale: down, riseSeconds: 30, fallSeconds: 60, standardError: 5,
            personalError: better ? 4 : 5, uphillSeconds: 3_000, downhillSeconds: 3_000, runCount: 20))
    fit.isBetter = better
    return fit
}

@Suite("Curve in effect from the weekly fits (IOS-189)")
struct GradeCostSettingsTests {
    private let week: TimeInterval = 7 * 86_400
    private let origin = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func athlete(_ fits: [GradeCostFitRecord]) -> AthleteProfile {
        var athlete = AthleteProfile.fixture(timeZoneIdentifier: "UTC")
        athlete.gradeCostFits = fits
        return athlete
    }

    @Test("one good fit changes nothing; two agreeing ones set the mean from the second's date")
    func twoAgree() {
        let one = athlete([fit(origin, up: 1.10)])
        #expect(one.gradeCostSettings.isEmpty)
        let two = athlete([fit(origin, up: 1.10), fit(origin + week, up: 1.14)])
        let setting = two.gradeCostSettings.first
        #expect(setting?.effectiveDate == origin + week)
        #expect(abs((setting?.model.uphillScale ?? 0) - 1.12) < 1e-12)
        #expect(two.gradeCostModel(asOf: origin + week - 1) == PersonalGradeCostModel())
        #expect(two.gradeCostModel(asOf: origin + 2 * week).uphillScale == setting?.model.uphillScale)
    }

    @Test("fits that disagree, or are not better, leave the standard curve")
    func noChange() {
        #expect(athlete([fit(origin, up: 1.05), fit(origin + week, up: 1.2)]).gradeCostSettings.isEmpty)
        #expect(athlete([fit(origin, up: 1.1), fit(origin + week, up: 1.1, better: false)]).gradeCostSettings.isEmpty)
    }

    @Test("a single odd week keeps the curve, two in a row go back to the standard one")
    func revert() {
        let fits = [
            fit(origin, up: 1.1), fit(origin + week, up: 1.1),
            fit(origin + 2 * week, up: 1, better: false),
            fit(origin + 3 * week, up: 1, better: false),
        ]
        let settings = athlete(fits).gradeCostSettings
        #expect(settings.count == 2)
        #expect(athlete(Array(fits.prefix(3))).gradeCostSettings.count == 1)
        #expect(settings[1].effectiveDate == origin + 3 * week && settings[1].model == PersonalGradeCostModel())
    }

    @Test("an older run keeps the curve of its own day")
    func olderRun() {
        let fits = [fit(origin, up: 1.1), fit(origin + week, up: 1.1)]
        #expect(athlete(fits).gradeCostModel(asOf: origin) == PersonalGradeCostModel())
    }

    @Test("the profile round-trips the fits, and an older profile decodes to none")
    func coding() throws {
        let profile = athlete([fit(origin, up: 1.1)])
        let data = try JSONEncoder().encode(profile)
        #expect(try JSONDecoder().decode(AthleteProfile.self, from: data).gradeCostFits == profile.gradeCostFits)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["gradeCostFits"] = nil
        let older = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(AthleteProfile.self, from: older).gradeCostFits.isEmpty)
    }
}

@Suite("Held-back errors kept on a fit (IOS-189)")
struct GradeCostFitErrorTests {
    private let date = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test("a record keeps both errors and says how much lower the personal one is")
    func improvement() throws {
        let record = fit(date, up: 1.1)
        #expect(record.standardError == 5 && record.personalError == 4)
        #expect(abs(try #require(record.improvement) - 0.2) < 1e-9)
        #expect(try #require(fit(date, up: 1, better: false).improvement) == 0)
    }

    @Test("a record without errors, or with a zero or non-finite standard error, has no improvement")
    func noImprovement() {
        var record = fit(date, up: 1.1)
        record.standardError = nil
        #expect(record.improvement == nil)
        record.standardError = 0
        #expect(record.improvement == nil)
        record.standardError = .infinity
        #expect(record.improvement == nil)
    }

    @Test("a record stored before the errors were kept decodes with none")
    func older() throws {
        let data = try JSONEncoder().encode(fit(date, up: 1.1))
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["standardError"] = nil
        object["personalError"] = nil
        let older = try JSONSerialization.data(withJSONObject: object)
        let record = try JSONDecoder().decode(GradeCostFitRecord.self, from: older)
        #expect(record.standardError == nil && record.personalError == nil && record.improvement == nil)
    }

    @Test("a record knows the fitting method that made it; one stored without a version is not current")
    func methodVersion() throws {
        let record = fit(date, up: 1.1)
        #expect(record.method == GradeCostFitter.version && record.isCurrent)
        let data = try JSONEncoder().encode(record)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["method"] = nil
        let older = try JSONDecoder().decode(GradeCostFitRecord.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(older.method == nil && !older.isCurrent)
        object["method"] = GradeCostFitter.version + 1
        let newer = try JSONDecoder().decode(GradeCostFitRecord.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(newer.isCurrent)
    }
}

@Suite("Weekly grade-cost fit on the model (IOS-189)")
@MainActor
struct TrainingModelGradeCostTests {
    private let today = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func makeModel() -> (InMemoryStore, TrainingModel) {
        let store = InMemoryStore()
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store,
            cycleStore: store, raceStore: store, athleteStore: store)
        return (store, TrainingModel(stores: stores, athlete: AthleteProfile.fixture(timeZoneIdentifier: "UTC")))
    }

    /// A 12-minute run over rolling ground with heart rate, one reading every 5 s.
    private func rolling(daysAgo: Double) -> Activity {
        let start = today.addingTimeInterval(-daysAgo * 86_400)
        var activity = Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 720)
        var altitude = 20.0
        for second in stride(from: 0, through: 720, by: 5) {
            let time = start.addingTimeInterval(Double(second))
            let grade = [0.0, 0.06, 0.0, -0.06][(second / 90) % 4]
            altitude += grade * 15
            activity.speed.append(SpeedSample(time: time, metersPerSecond: 3))
            activity.elevationSamples = (activity.elevationSamples ?? []) + [ElevationSample(time: time, meters: altitude)]
            activity.heartRate.append(HeartRateSample(time: time, bpm: 145 + 10 * grade * 10 + Double(second) / 60))
        }
        return activity
    }

    @Test("a fit is recorded from stored runs, and not again within a week")
    func weekly() async throws {
        let (store, model) = makeModel()
        try await store.upsert((1...5).map { rolling(daysAgo: Double($0) * 3) })
        #expect(try await model.updateGradeCostFit(asOf: today))
        #expect(model.athlete.gradeCostFits.count == 1 && model.athlete.gradeCostFits[0].runCount == 5)
        #expect(try await model.updateGradeCostFit(asOf: today.addingTimeInterval(6 * 86_400)) == false)
        #expect(try await model.updateGradeCostFit(asOf: today.addingTimeInterval(8 * 86_400)))
        #expect(model.athlete.gradeCostFits.count == 2)
    }

    @Test("fits made by an older fitting method are dropped and a new fit is made at once, whether or not they kept errors")
    func staleFitsReplaced() async throws {
        let (store, model) = makeModel()
        try await store.upsert((1...5).map { rolling(daysAgo: Double($0) * 3) })
        var made = GradeCostFitRecord(
            date: today.addingTimeInterval(-86_400), uphillScale: 1.2, downhillScale: 1, riseSeconds: 30, fallSeconds: 60,
            uphillSeconds: 24_000, downhillSeconds: 20_000, runCount: 25, isBetter: true)
        made.standardError = 5
        made.personalError = 4
        made.method = nil
        let stale = made
        try await model.updateAthlete(asOf: today) { var copy = $0; copy.gradeCostFits = [stale]; return copy }
        #expect(try await model.updateGradeCostFit(asOf: today))
        #expect(model.athlete.gradeCostFits.count == 1)
        #expect(model.athlete.gradeCostFits[0].date == today && model.athlete.gradeCostFits[0].isCurrent)
        // Once current, the week's wait applies again.
        #expect(try await model.updateGradeCostFit(asOf: today.addingTimeInterval(86_400)) == false)
    }

    @Test("with too few runs nothing is recorded, so a relaunch tries again")
    func tooFew() async throws {
        let (store, model) = makeModel()
        try await store.upsert((1...3).map { rolling(daysAgo: Double($0) * 3) })
        #expect(try await model.updateGradeCostFit(asOf: today) == false)
        #expect(model.athlete.gradeCostFits.isEmpty)
    }

    @Test("a failed attempt is not repeated, and so the runs are not read again, within a week")
    func attemptRemembered() async throws {
        let (store, model) = makeModel()
        try await store.upsert((1...3).map { rolling(daysAgo: Double($0) * 3) })
        #expect(try await model.updateGradeCostFit(asOf: today) == false)
        // Enough runs now, but the model has just tried.
        try await store.upsert((4...6).map { rolling(daysAgo: Double($0) * 3) })
        #expect(try await model.updateGradeCostFit(asOf: today.addingTimeInterval(86_400)) == false)
        #expect(try await model.updateGradeCostFit(asOf: today.addingTimeInterval(8 * 86_400)))
    }
}

@Suite("The curve in effect reaches the classifier (IOS-189)")
struct GradeCurveClassifierTests {
    @Test("the zone context carries the curve of the activity's day")
    func zoneContext() {
        let run = Activity(source: .healthKit(UUID()), sport: .running, start: Date(timeIntervalSinceReferenceDate: 800_000_000), duration: 600)
        func record(_ days: Double) -> GradeCostFitRecord {
            GradeCostFitRecord(
                date: run.start.addingTimeInterval(days * 86_400), uphillScale: 1.1, downhillScale: 1, riseSeconds: 30,
                fallSeconds: 60, uphillSeconds: 3_000, downhillSeconds: 3_000, runCount: 12, isBetter: true)
        }
        var athlete = AthleteProfile.fixture()
        athlete.gradeCostFits = [record(-14), record(-7)]
        #expect(PerformedIntensityClassifier().zoneContext(for: run, athlete: athlete)?.gradeModel.uphillScale == 1.1)
        athlete.gradeCostFits = [record(7), record(14)]
        #expect(PerformedIntensityClassifier().zoneContext(for: run, athlete: athlete)?.gradeModel == PersonalGradeCostModel())
    }
}
