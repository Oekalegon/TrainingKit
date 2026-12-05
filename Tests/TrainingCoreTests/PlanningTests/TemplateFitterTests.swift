import Foundation
import Testing
@testable import TrainingCore

@Suite("TemplateAnalysis")
struct TemplateAnalysisTests {
    let athlete = AthleteProfile.fixture()

    @Test("interval templates report the work lengths their parameters reach")
    func intervalWorkLengths() throws {
        #expect(try BuiltInWorkoutTemplates.shortIntervalRun.analysis(athlete: athlete).workLength == 30...120)
        #expect(try BuiltInWorkoutTemplates.longIntervalRun.analysis(athlete: athlete).workLength == 180...300)
        #expect(try BuiltInWorkoutTemplates.cruiseIntervalRun.analysis(athlete: athlete).workLength == 300...900)
        #expect(try BuiltInWorkoutTemplates.fartlekZone4.analysis(athlete: athlete).workLength == 60...300)
        // Zone 5 efforts of 30-120 s and Zone 4 of 90-360 s, around a fixed 10-minute Zone 3 run.
        #expect(try BuiltInWorkoutTemplates.mixedIntervalRun.analysis(athlete: athlete).workLength == 30...600)
    }

    @Test("a distance-based effort is timed with the pace model")
    func distanceWorkLength() throws {
        let analysis = try BuiltInWorkoutTemplates.shortIntervalRunTrack.analysis(athlete: athlete)
        let pace = athlete.paceModel
        #expect(analysis.workLength == pace.duration(forMeters: 50, atZone: 5)...pace.duration(forMeters: 800, atZone: 5))
    }

    @Test("counts, work time and duration cover the repetitions range")
    func countsAndDurations() throws {
        let analysis = try BuiltInWorkoutTemplates.longIntervalRun.analysis(athlete: athlete)
        #expect(analysis.workCount == 3...8)
        let workSeconds: ClosedRange<TimeInterval> = 540...2400
        #expect(analysis.workSeconds == workSeconds)
        // 15 minutes of warmup, ramp-in and cooldown around reps x (work + rest).
        let shortest: TimeInterval = 900 + 3 * 300
        let longest: TimeInterval = 900 + 8 * 540
        #expect(analysis.duration == shortest...longest)
    }

    @Test("easy and long templates have no hard work; the tempo run's effort is one hard step")
    func easyHasNoHardWork() throws {
        let easy = try BuiltInWorkoutTemplates.easyRun.analysis(athlete: athlete)
        #expect(!easy.hasHardWork && easy.workLength == nil && easy.workCount == 0...0)
        let easyDuration: ClosedRange<TimeInterval> = 1500...4200
        #expect(easy.duration == easyDuration)
        let tempo = try BuiltInWorkoutTemplates.tempoRun.analysis(athlete: athlete)
        let tempoWork: ClosedRange<TimeInterval> = 900...2700
        #expect(tempo.workLength == tempoWork && tempo.workCount == 1...1)
    }

    @Test("an RPE of 7 or more is hard work, a hill repeat is")
    func rpeIsHard() throws {
        #expect(try BuiltInWorkoutTemplates.sarcomereRun.analysis(athlete: athlete).workLength == 30...90)
        #expect(try BuiltInWorkoutTemplates.baseHillSprints.analysis(athlete: athlete).workLength == 8...8)
    }

    @Test("zone 2 work in a repeated block with a recovery is an interval, an easy run's zone 2 body is not")
    func zoneTwoIntervals() throws {
        let repeats = try BuiltInWorkoutTemplates.enduranceRepeats.analysis(athlete: athlete)
        let pace = athlete.paceModel
        #expect(repeats.workLength == pace.duration(forMeters: 400, atZone: 2)...pace.duration(forMeters: 6_400, atZone: 2))
        #expect(repeats.workCount == 2...30)
        // The long run's easy legs are zone 2 work outside the repeated block.
        let longRun = try BuiltInWorkoutTemplates.longRunEnduranceIntervals.analysis(athlete: athlete)
        #expect(longRun.workCount == 2...4)
        #expect(try BuiltInWorkoutTemplates.longRun.analysis(athlete: athlete).workLength == nil)
        #expect(try BuiltInWorkoutTemplates.easyRun.analysis(athlete: athlete).workLength == nil)
    }

    @Test("strides with no target are not hard work, the 90 s interval after them is")
    func stridesAreNotHard() throws {
        let analysis = try BuiltInWorkoutTemplates.glycogenStoreRun.analysis(athlete: athlete)
        #expect(analysis.workLength == 90...90 && analysis.workCount == 1...1)
    }

    @Test("a repeated block without a recovery step is not an interval set, nor is a single run")
    func needsRecoveryAndRepetition() throws {
        func template(repetitions: TemplateValue<Int>, recovery: Bool) -> WorkoutTemplate {
            var steps = [TemplateStep(kind: .work, goal: .time(.fixed(300)), target: .heartRateZone(2))]
            if recovery { steps.append(TemplateStep(kind: .recovery, goal: .time(.fixed(30)), target: .heartRateZone(1))) }
            return WorkoutTemplate(name: "t", sport: .running, parameters: [], blocks: [TemplateBlock(steps: steps, repetitions: repetitions)])
        }
        #expect(try template(repetitions: .fixed(4), recovery: true).analysis(athlete: athlete).workLength == 300...300)
        #expect(try template(repetitions: .fixed(4), recovery: false).analysis(athlete: athlete).workLength == nil)
        #expect(try template(repetitions: .fixed(1), recovery: true).analysis(athlete: athlete).workLength == nil)
    }

    @Test("the fitter matches a zone 2 interval template on work length and sets the effort distance")
    func fitterMatchesZoneTwoIntervals() throws {
        let profile = SessionProfile(sessionType: .interval, workLength: 300...700)
        let result = TemplateFitter.fit(profile: profile, targetSeconds: 3_600, templates: [BuiltInWorkoutTemplates.enduranceRepeats, BuiltInWorkoutTemplates.easyRun], athlete: athlete)
        guard case .fit(let choice) = result else { Issue.record("expected a fit"); return }
        #expect(choice.template.name == "Muscular Endurance Repeats")
    }

    @Test("the analysis carries sport, tag and archived state")
    func carriesMetadata() throws {
        var template = BuiltInWorkoutTemplates.easyRun
        template.archivedDate = Date(timeIntervalSince1970: 0)
        let analysis = try template.analysis(athlete: athlete)
        #expect(analysis.isArchived && analysis.sport == .running && analysis.sessionType == .easy)
    }

    @Test("every built-in template can be analysed and the interval-like ones are tagged")
    func everyBuiltInAnalyses() throws {
        for template in BuiltInWorkoutTemplates.all {
            _ = try template.analysis(athlete: athlete)
        }
        let untagged = BuiltInWorkoutTemplates.all.filter { $0.sessionType == nil }.map(\.name)
        #expect(Set(untagged) == ["Max heart rate test", "Lactate threshold test (30 min)"])
    }
}

@Suite("SessionProfile")
struct SessionProfileTests {
    @Test("progression steps linearly from the low to the high end of the work length")
    func progression() {
        let profile = SessionProfile(sessionType: .interval, workLength: 180...300)
        #expect(profile.progressedWorkLength(microIndex: 0, of: 5) == 180)
        #expect(profile.progressedWorkLength(microIndex: 1, of: 5) == 210)
        #expect(profile.progressedWorkLength(microIndex: 4, of: 5) == 300)
        #expect(profile.progressedWorkLength(microIndex: 9, of: 5) == 300)
        #expect(profile.progressedWorkLength(microIndex: 0, of: 1) == 240)
        #expect(SessionProfile(sessionType: .easy).progressedWorkLength(microIndex: 0, of: 3) == nil)
    }

    @Test("the work distance steps linearly from the low to the high end, and only a profile with one has it")
    func distanceProgression() {
        let profile = SessionProfile(sessionType: .long, workDistance: 3_000...10_000, workCount: 1...1)
        #expect(profile.progressedWorkDistance(microIndex: 0, of: 8) == 3_000)
        #expect(profile.progressedWorkDistance(microIndex: 7, of: 8) == 10_000)
        #expect(profile.progressedWorkDistance(microIndex: 0, of: 1) == 6_500)
        #expect(SessionProfile(sessionType: .long).progressedWorkDistance(microIndex: 0, of: 3) == nil)
        #expect(SessionProfile(sessionType: .long, workDistance: -1...5).workDistance == nil)
    }

    @Test("a profile with a work distance round-trips, and an old payload without one decodes")
    func distanceCodable() throws {
        let profile = SessionProfile(sessionType: .long, workDistance: 4_000...8_000, workCount: 1...1, raceTargetFraction: 1)
        #expect(try JSONDecoder().decode(SessionProfile.self, from: JSONEncoder().encode(profile)) == profile)
        let old = try JSONDecoder().decode(SessionProfile.self, from: Data(#"{"sessionType":"long"}"#.utf8))
        #expect(old.workDistance == nil)
    }

    @Test("invalid values are dropped")
    func invalidValues() {
        let profile = SessionProfile(sessionType: .interval, workLength: -5...10, workCount: -1...3, raceTargetFraction: .nan)
        #expect(profile.workLength == nil && profile.workCount == nil && profile.raceTargetFraction == nil)
    }

    @Test("round trips, and decodes with only a session type")
    func codable() throws {
        let profile = SessionProfile(sessionType: .interval, workLength: 180...300, workCount: 3...6, raceTargetFraction: 0.95)
        #expect(try JSONDecoder().decode(SessionProfile.self, from: JSONEncoder().encode(profile)) == profile)
        let bare = try JSONDecoder().decode(SessionProfile.self, from: Data(#"{"sessionType":"long"}"#.utf8))
        #expect(bare == SessionProfile(sessionType: .long))
    }

    @Test("a paradigm keeps its profiles per phase and skips one with an unknown session type")
    func paradigmProfiles() throws {
        let paradigm = TrainingParadigm(name: "Test", sessionProfiles: [.build: [SessionProfile(sessionType: .interval, workLength: 180...300), SessionProfile(sessionType: .long)]])
        let decoded = try JSONDecoder().decode(TrainingParadigm.self, from: JSONEncoder().encode(paradigm))
        #expect(decoded.sessionProfiles == paradigm.sessionProfiles)
        let json = #"{"name":"X","sessionProfiles":{"build":[{"sessionType":"nonsense"},{"sessionType":"easy"}]}}"#
        #expect(try JSONDecoder().decode(TrainingParadigm.self, from: Data(json.utf8)).sessionProfiles == [.build: [SessionProfile(sessionType: .easy)]])
        #expect(try JSONDecoder().decode(TrainingParadigm.self, from: Data(#"{"name":"X"}"#.utf8)).sessionProfiles.isEmpty)
        #expect(TrainingParadigm.polarized8020.sessionProfiles.isEmpty)
    }
    @Test("a race-target fraction can drift across a phase, linearly from the first micro to the last")
    func fractionDrift() {
        let fast = SessionProfile(sessionType: .interval, raceTargetFraction: 1.14, endRaceTargetFraction: 1.06)
        #expect(fast.progressedRaceTargetFraction(microIndex: 0, of: 5) == 1.14)
        #expect(abs(fast.progressedRaceTargetFraction(microIndex: 2, of: 5)! - 1.10) < 1e-9)
        #expect(abs(fast.progressedRaceTargetFraction(microIndex: 4, of: 5)! - 1.06) < 1e-9)
        #expect(fast.progressedRaceTargetFraction(microIndex: 0, of: 1) == 1.14)
        #expect(SessionProfile(sessionType: .interval, raceTargetFraction: 1.0).progressedRaceTargetFraction(microIndex: 3, of: 5) == 1.0)
        #expect(SessionProfile(sessionType: .interval, endRaceTargetFraction: 1.0).progressedRaceTargetFraction(microIndex: 0, of: 5) == nil)
        let decoded = try? JSONDecoder().decode(SessionProfile.self, from: JSONEncoder().encode(fast))
        #expect(decoded == fast)
        // A profile stored before the end fraction existed decodes without one.
        let legacy = try? JSONDecoder().decode(SessionProfile.self, from: Data(#"{"sessionType":"interval","raceTargetFraction":1.1}"#.utf8))
        #expect(legacy == SessionProfile(sessionType: .interval, raceTargetFraction: 1.1))
        #expect(legacy?.endRaceTargetFraction == nil)
    }

    @Test("the triphasic paradigm carries the decided profiles and the polarized one none")
    func triphasicProfiles() {
        let triphasic = TrainingParadigm.triphasic.sessionProfiles
        #expect(triphasic[.base] == [SessionProfile(sessionType: .hillRepeats, workLength: 0...8)])
        #expect(triphasic[.structural]?.map(\.raceTargetFraction) == [1.14, 0.86])
        #expect(triphasic[.structural]?.map(\.endRaceTargetFraction) == [1.06, 0.94])
        #expect(triphasic[.structural]?.map(\.workLength) == [60...130, 150...2600])
        #expect(triphasic[.specific]?.first?.raceTargetFraction == 1.0 && triphasic[.taper]?.first?.raceTargetFraction == 1.0)
        #expect(triphasic[.conditioning] == nil)
        #expect(TrainingParadigm.polarized8020.sessionProfiles.isEmpty)
    }

    @Test("a request asks for 2, 3 and 4 hard sessions for micros of 7, 10 and 14 days unless told otherwise")
    func hardSessionDefaults() {
        #expect([7, 10, 14].map { PlanRequest.defaultHardSessionsPerMicro(microLengthDays: $0) } == [2, 3, 4])
        // Other lengths are 2 per 7 days, rounded.
        #expect([8, 12, 21].map { PlanRequest.defaultHardSessionsPerMicro(microLengthDays: $0) } == [2, 3, 6])
    }
}

@Suite("TemplateFitter")
struct TemplateFitterTests {
    let athlete = AthleteProfile.fixture()
    let intervals = SessionProfile(sessionType: .interval, workLength: 180...300)

    private func choice(_ fit: TemplateFit) throws -> TemplateChoice {
        guard case .fit(let choice) = fit else { throw FitterTestError.missing }
        return choice
    }

    private func fit(_ profile: SessionProfile, target: TimeInterval = 3600, templates: [WorkoutTemplate] = BuiltInWorkoutTemplates.all, previous: [UUID] = [], workLength: TimeInterval? = nil) -> TemplateFit {
        TemplateFitter.fit(profile: profile, targetSeconds: target, templates: templates, previous: previous, workLength: workLength, athlete: athlete)
    }

    @Test("the filter excludes templates whose work lengths miss the profile, and keeps those that overlap")
    func filter() throws {
        // Short interval run (30-120 s) is out; Long Interval Runs (180-300 s) and Mixed (30-600 s) stay in.
        let both = [BuiltInWorkoutTemplates.shortIntervalRun, BuiltInWorkoutTemplates.longIntervalRun]
        #expect(try choice(fit(intervals, templates: both)).template.id == BuiltInWorkoutTemplates.longIntervalRun.id)
        #expect(fit(intervals, templates: [BuiltInWorkoutTemplates.shortIntervalRun]) == .missingTemplate(intervals))
        let mixed = try choice(fit(intervals, templates: [BuiltInWorkoutTemplates.mixedIntervalRun]))
        #expect(mixed.template.id == BuiltInWorkoutTemplates.mixedIntervalRun.id)
    }

    @Test("the filter requires the session type tag; an untagged, archived or non-running template never matches")
    func tagAndStatus() {
        var untagged = BuiltInWorkoutTemplates.longIntervalRun
        untagged.sessionType = nil
        var archived = BuiltInWorkoutTemplates.longIntervalRun
        archived.archivedDate = Date(timeIntervalSince1970: 0)
        var cycling = BuiltInWorkoutTemplates.longIntervalRun
        cycling.sport = .cycling
        #expect(fit(intervals, templates: [untagged, archived, cycling]) == .missingTemplate(intervals))
        #expect(fit(SessionProfile(sessionType: .interval), templates: []) == .missingTemplate(SessionProfile(sessionType: .interval)))
    }

    @Test("a work count outside what the template can do excludes it")
    func workCountFilter() {
        let profile = SessionProfile(sessionType: .interval, workLength: 180...300, workCount: 10...12)
        #expect(fit(profile, templates: [BuiltInWorkoutTemplates.longIntervalRun]) == .missingTemplate(profile))
    }

    @Test("an athlete's own template takes part when it is tagged")
    func athleteTemplate() throws {
        let custom = WorkoutTemplate(
            name: "My 4 minutes", sport: .running,
            parameters: [WorkoutTemplateParameter(key: "reps", name: "Reps", unit: .count, defaultValue: 4, range: 2...10)],
            blocks: [TemplateBlock(steps: [
                TemplateStep(kind: .work, goal: .time(.fixed(240)), target: .heartRateZone(4)),
                TemplateStep(kind: .recovery, goal: .time(.fixed(120)), target: .heartRateZone(1)),
            ], repetitions: .parameter("reps"))],
            sessionType: .interval
        )
        let picked = try choice(fit(intervals, target: 1800, templates: [custom]))
        #expect(picked.template.id == custom.id)
        // 5 x (240 + 120) = 1800.
        #expect(picked.values["reps"] == 5 && picked.seconds == 1800 && picked.error == 0)
    }

    @Test("closest fit sets the work length and solves the repetitions for the target duration")
    func closestFit() throws {
        let picked = try choice(fit(intervals, target: 3600, templates: [BuiltInWorkoutTemplates.longIntervalRun]))
        #expect(picked.values["work"] == 240)
        // 900 s fixed + reps x (240 + rest 180 default): 6 reps = 3420, 7 reps = 3840; 3420 is 5 % off, 3840 is 6.7 % off.
        #expect(picked.values["reps"] == 6)
        #expect(picked.values["rest"] == 180)
        #expect(picked.seconds == 3420)
        #expect(abs(picked.error - 180.0 / 3600) < 1e-9)
    }

    @Test("an explicit work length is clamped to the template's range")
    func explicitWorkLength() throws {
        let long = try choice(fit(intervals, templates: [BuiltInWorkoutTemplates.longIntervalRun], workLength: 400))
        #expect(long.values["work"] == 300)
        let short = try choice(fit(intervals, templates: [BuiltInWorkoutTemplates.longIntervalRun], workLength: 200))
        #expect(short.values["work"] == 200)
    }

    @Test("a distance-based effort is solved through the pace model")
    func distanceEffort() throws {
        let profile = SessionProfile(sessionType: .interval, workLength: 90...90)
        let picked = try choice(fit(profile, templates: [BuiltInWorkoutTemplates.shortIntervalRunTrack]))
        let meters = picked.values["distance"]!
        #expect(abs(athlete.paceModel.duration(forMeters: meters, atZone: 5) - 90) < 0.01)
    }

    @Test("a long run is sized by its distance parameter to the target duration")
    func longRunVolume() throws {
        let profile = SessionProfile(sessionType: .long)
        let target = 5400.0
        let picked = try choice(fit(profile, target: target, templates: [BuiltInWorkoutTemplates.longRun]))
        #expect(abs(picked.seconds - target) < 1)
        // A target beyond the template's reach takes the end of the range.
        let far = try choice(fit(profile, target: 100_000, templates: [BuiltInWorkoutTemplates.longRun]))
        #expect(far.values["distance"] == 35_000)
    }

    @Test("equal fits break by name, then by id")
    func tie() throws {
        var a = BuiltInWorkoutTemplates.easyRun
        a.name = "A easy"
        var b = BuiltInWorkoutTemplates.easyRun
        b.name = "B easy"
        let picked = try choice(fit(SessionProfile(sessionType: .easy), target: 1800, templates: [b, a]))
        #expect(picked.template.name == "A easy")
        let c = WorkoutTemplate(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, name: a.name, sport: a.sport, parameters: a.parameters, blocks: a.blocks, sessionType: a.sessionType)
        #expect(try choice(fit(SessionProfile(sessionType: .easy), target: 1800, templates: [a, c])).template.id == c.id)
    }

    @Test("rotation moves off the previous template when another fits about as well, not when it fits much worse")
    func rotation() throws {
        let long = BuiltInWorkoutTemplates.longIntervalRun
        let mixed = BuiltInWorkoutTemplates.mixedIntervalRun
        let templates = [long, mixed]
        let first = try choice(fit(intervals, templates: templates))
        let second = try choice(fit(intervals, templates: templates, previous: [first.template.id]))
        #expect(first.template.id != second.template.id)
        #expect(second.error <= first.error + TemplateFitter.rotationTolerance)
        // Alone, the previous template is used again.
        #expect(try choice(fit(intervals, templates: [long], previous: [long.id])).template.id == long.id)
        // A previous template that fits far better stays when the other is more than 10 points worse.
        let flexible = BuiltInWorkoutTemplates.easyRun
        let fixed = WorkoutTemplate(
            name: "Fixed two hours", sport: .running, parameters: [],
            blocks: [TemplateBlock(steps: [TemplateStep(kind: .work, goal: .time(.fixed(7200)), target: .heartRateZone(2))])],
            sessionType: .easy
        )
        let easy = SessionProfile(sessionType: .easy)
        #expect(try choice(fit(easy, target: 3600, templates: [flexible, fixed], previous: [flexible.id])).template.id == flexible.id)
        // When both fit equally badly, the previous one gives way.
        let tie = try choice(fit(easy, target: 3600, templates: [flexible, fixed], previous: [fixed.id]))
        #expect(tie.template.id == flexible.id)
    }

    @Test("progression steps the work length across the micros of a phase, for 7, 10 and 14-day micros")
    func progressionAcrossMicros() throws {
        // The volume per session grows with the micro length; the work length depends only on the micro's place.
        for (days, target) in [(7, 2400.0), (10, 3000.0), (14, 3800.0)] {
            var lengths: [Double] = []
            for index in 0..<4 {
                let work = intervals.progressedWorkLength(microIndex: index, of: 4)
                let picked = try choice(fit(intervals, target: target, templates: [BuiltInWorkoutTemplates.longIntervalRun], workLength: work))
                lengths.append(picked.values["work"]!)
                #expect(picked.error < 0.1, "\(days)-day micro \(index)")
            }
            #expect(lengths == [180, 220, 260, 300])
        }
    }

    @Test("the repetitions grow with the micro length at the same work length")
    func repetitionsFollowVolume() throws {
        let reps = try [2700.0, 3600, 5400].map { target in
            try choice(fit(intervals, target: target, templates: [BuiltInWorkoutTemplates.longIntervalRun])).values["reps"]!
        }
        #expect(reps == reps.sorted() && reps.first! < reps.last!)
    }

    @Test("each built-in tag finds a template: easy, recovery, long, tempo, interval, hill repeats")
    func everyTypeHasBuiltIn() throws {
        for type in [SessionType.easy, .recovery, .long, .tempo, .interval, .hillRepeats] {
            _ = try choice(fit(SessionProfile(sessionType: type)))
        }
        #expect(fit(SessionProfile(sessionType: .race)) == .missingTemplate(SessionProfile(sessionType: .race)))
    }

    /// The solver as it was before the closed-form step (MVP5-151): bisection only.
    private func bisect(_ range: ClosedRange<Double>, toward goal: Double, using function: (Double) -> Double) -> Double {
        if function(range.lowerBound) >= goal { return range.lowerBound }
        if function(range.upperBound) <= goal { return range.upperBound }
        var (low, high) = (range.lowerBound, range.upperBound)
        for _ in 0..<50 {
            let middle = (low + high) / 2
            if function(middle) < goal { low = middle } else { high = middle }
        }
        return (low + high) / 2
    }

    @Test("the solver gives what bisection gives: for linear, curved and kinked functions and for goals outside the range")
    func solveMatchesBisection() {
        let functions: [(String, (Double) -> Double)] = [
            ("linear", { 60 + 3 * $0 }),
            ("flat", { _ in 100 }),
            ("curved", { 10 + $0 * $0 * $0 }),
            ("kinked", { $0 < 40 ? $0 : 40 + 5 * ($0 - 40) }),
            // Goals that are multiples of 10 land on the start of a step, where the two agree; inside a step they may not (see `solve`).
            ("stepped", { ($0 / 10).rounded(.down) * 10 }),
        ]
        for (name, function) in functions {
            for goal in stride(from: 0.0, through: 500, by: name == "stepped" ? 10 : 17.5) {
                let expected = bisect(0...100, toward: goal, using: function)
                let solved = TemplateFitter.solve(0...100, toward: goal, using: function)
                #expect(abs(solved - expected) <= 1e-6, "\(name), goal \(goal): \(solved) against \(expected)")
            }
        }
    }

    @Test("a linear function is solved in three evaluations, not fifty")
    func solveIsCheapForLinear() {
        var calls = 0
        let value = TemplateFitter.solve(0...1, toward: 150, using: { calls += 1; return 60 + 300 * $0 })
        #expect(abs(value - 0.3) < 1e-12)
        #expect(calls == 3)
    }

    // MARK: Phase pace (MVP5-150)

    /// An interval template with one hard step in `zone`, named so that "A" sorts before "B" when the fit is a tie.
    private func repeats(_ name: String, zone: Int) -> WorkoutTemplate {
        WorkoutTemplate(
            name: name, sport: .running,
            parameters: [WorkoutTemplateParameter(key: "reps", name: "Reps", unit: .count, defaultValue: 4, range: 2...10)],
            blocks: [TemplateBlock(steps: [
                TemplateStep(kind: .work, goal: .time(.fixed(240)), target: .heartRateZone(zone)),
                TemplateStep(kind: .recovery, goal: .time(.fixed(120)), target: .heartRateZone(1)),
            ], repetitions: .parameter("reps"))],
            sessionType: .interval
        )
    }

    private func fit(phasePace: Double?, templates: [WorkoutTemplate]) throws -> TemplateChoice {
        let phase = phasePace.map { TemplateFitter.PhasePace(secondsPerKilometer: $0, paceModel: athlete.paceModel) }
        return try choice(TemplateFitter.fit(
            profile: SessionProfile(sessionType: .interval), targetSeconds: 1800,
            prepared: TemplateFitter.prepare(templates, athlete: athlete), phase: phase, athlete: athlete
        ))
    }

    @Test("a race-pace profile picks the template whose zone holds the phase pace, whatever the zone is")
    func phasePaceDecidesByZone() throws {
        let z3 = repeats("A Zone 3", zone: 3)
        let z4 = repeats("B Zone 4", zone: 4)
        // The fixture athlete: zone 3 is 249 to 273 s/km, zone 4 230 to 249.
        #expect(try fit(phasePace: nil, templates: [z3, z4]).template.id == z3.id)
        #expect(try fit(phasePace: 260, templates: [z4, z3]).template.id == z3.id)
        #expect(try fit(phasePace: 240, templates: [z3, z4]).template.id == z4.id)
        // A race pace in zone 3 is no reason to avoid a zone 3 template.
        #expect(try fit(phasePace: 270, templates: [z4, z3]).template.id == z3.id)
    }

    @Test("when no template's zone holds the phase pace the best fit is kept, to be reported by the resolver")
    func phasePaceNoTemplateHolds() throws {
        let z3 = repeats("A Zone 3", zone: 3)
        let z4 = repeats("B Zone 4", zone: 4)
        #expect(try fit(phasePace: 400, templates: [z3, z4]).template.id == z3.id)
        // Faster than every zone.
        #expect(try fit(phasePace: 150, templates: [z3, z4]).template.id == z3.id)
    }

    @Test("a hard step with another target than a zone, or no hard step with a zone, does not exclude a template")
    func phasePaceNeutralTemplates() throws {
        var effort = repeats("A Effort", zone: 3)
        effort.blocks[0].steps[0].target = .rpe(8)
        let z4 = repeats("B Zone 4", zone: 4)
        #expect(try fit(phasePace: 240, templates: [effort, z4]).template.id == effort.id)
    }

    @Test("the holding templates are judged on the pace model they are given, not the athlete's current one")
    func phasePaceUsesTheGivenPaceModel() throws {
        let zone4 = repeats("A Zone 4", zone: 4)
        let zone2 = repeats("B Zone 2", zone: 2)
        let faster = PaceModel(thresholdPaceSecondsPerKilometer: 200)
        let pace = 240.0
        // The premise: 240 s/km is a zone 4 pace for the fixture athlete and a zone 2 pace for a 200 s/km threshold.
        #expect(StepTargetResolver.paceRange(zone: 4, in: athlete.paceModel)?.contains(pace) == true)
        #expect(StepTargetResolver.paceRange(zone: 2, in: faster)?.contains(pace) == true)
        let prepared = TemplateFitter.prepare([zone4, zone2], athlete: athlete)

        func picked(_ model: PaceModel) throws -> TemplateChoice {
            try choice(TemplateFitter.fit(
                profile: SessionProfile(sessionType: .interval), targetSeconds: 1800, prepared: prepared,
                phase: TemplateFitter.PhasePace(secondsPerKilometer: pace, paceModel: model), athlete: athlete
            ))
        }
        #expect(try picked(athlete.paceModel).template.id == zone4.id)
        // The name would pick the zone 4 template; the faster athlete's zone decides.
        #expect(try picked(faster).template.id == zone2.id)
    }

    @Test("a hard step in zone positions holds the pace that lies in those positions, not the rest of the zone")
    func phasePaceWithZonePositions() throws {
        func positions(_ name: String, _ range: ClosedRange<Double>) -> WorkoutTemplate {
            var template = repeats(name, zone: 3)
            template.blocks[0].steps[0].target = .heartRateZoneRange(range)
            return template
        }
        // Zone 3 is 249.6 to 270.4 s/km for the fixture athlete; 3.0...3.4 is its slower 40 % (262 to 270 s/km).
        let low = positions("A Z3.0-3.4", 3.0...3.4)
        let high = positions("B Z3.6-4.0", 3.6...4.0)
        #expect(try fit(phasePace: 266, templates: [high, low]).template.id == low.id)
        #expect(try fit(phasePace: 253, templates: [low, high]).template.id == high.id)
    }

    @Test("a template with a phase-intensity step holds any phase pace; without a phase pace it takes part only when nothing else does")
    func phaseIntensityTemplates() throws {
        let z3 = repeats("B Zone 3", zone: 3)
        var phaseRepeats = repeats("A Phase intensity", zone: 3)
        phaseRepeats.blocks[0].steps[0].target = .phaseIntensity
        // 400 s/km is no pace of zone 3, but the phase-intensity template makes its zone from the pace.
        #expect(try fit(phasePace: 400, templates: [z3, phaseRepeats]).template.id == phaseRepeats.id)
        #expect(try fit(phasePace: 150, templates: [z3, phaseRepeats]).template.id == phaseRepeats.id)
        // Where both hold the pace, the template with a fixed zone wins, whatever the names or the fit.
        #expect(try fit(phasePace: 260, templates: [phaseRepeats, z3]).template.id == z3.id)
        // No phase pace (a profile without a fraction): the phase-intensity template waits for a template with a zone.
        #expect(try fit(phasePace: nil, templates: [z3, phaseRepeats]).template.id == z3.id)
        #expect(try fit(phasePace: nil, templates: [phaseRepeats]).template.id == phaseRepeats.id)
    }

    @Test("rotation moves to another template that holds the pace, never to one that does not")
    func rotationStaysInTheHoldingPool() throws {
        let outside = repeats("A Zone 4", zone: 4)
        let first = repeats("B Zone 3 first", zone: 3)
        let second = repeats("C Zone 3 second", zone: 3)
        let prepared = TemplateFitter.prepare([outside, first, second], athlete: athlete)
        let phase = TemplateFitter.PhasePace(secondsPerKilometer: 260, paceModel: athlete.paceModel)

        let picked = try choice(TemplateFitter.fit(
            profile: SessionProfile(sessionType: .interval), targetSeconds: 1800, prepared: prepared,
            phase: phase, previous: [first.id], athlete: athlete
        ))
        #expect(picked.template.id == second.id)
    }

    @Test("a template with no hard step cannot do work at the phase pace: it takes part only when none holds")
    func templateWithoutHardStep() throws {
        var easy = repeats("A Easy only", zone: 1)
        easy.blocks[0].repetitions = .fixed(1)
        easy.blocks[0].steps = [TemplateStep(kind: .work, goal: .time(.fixed(1800)), target: .heartRateZone(1))]
        let z3 = repeats("B Zone 3", zone: 3)
        let phase = TemplateFitter.PhasePace(secondsPerKilometer: 260, paceModel: athlete.paceModel)

        func picked(_ templates: [WorkoutTemplate]) throws -> TemplateChoice {
            try choice(TemplateFitter.fit(
                profile: SessionProfile(sessionType: .interval), targetSeconds: 1800,
                prepared: TemplateFitter.prepare(templates, athlete: athlete), phase: phase, athlete: athlete
            ))
        }
        #expect(try picked([easy, z3]).template.id == z3.id)
        #expect(try picked([easy]).template.id == easy.id)
    }

    @Test("instantiating a built-in template keeps its blocks and steps, so a workout step can be traced to its template step")
    func instantiateKeepsBlocksAndSteps() throws {
        for template in BuiltInWorkoutTemplates.all {
            let workout = try template.instantiate(values: Dictionary(uniqueKeysWithValues: template.parameters.map { ($0.key, $0.defaultValue) }))
            #expect(workout.blocks.count == template.blocks.count, "\(template.name)")
            #expect(zip(workout.blocks, template.blocks).allSatisfy { $0.steps.count == $1.steps.count }, "\(template.name)")
        }
    }
}

private enum FitterTestError: Error { case missing }

@Suite("TemplateFitter work distance")
struct TemplateFitterWorkDistanceTests {
    let athlete = AthleteProfile.fixture()
    private let profile = SessionProfile(sessionType: .long, workDistance: 3_000...10_000, workCount: 1...1, raceTargetFraction: 1)

    private func fit(
        templates: [WorkoutTemplate], workDistance: Double, targetSeconds: TimeInterval = 20_000, phase: TemplateFitter.PhasePace? = nil
    ) -> TemplateFit {
        TemplateFitter.fit(
            profile: profile, targetSeconds: targetSeconds, prepared: TemplateFitter.prepare(templates, athlete: athlete), phase: phase,
            workDistance: workDistance, athlete: athlete
        )
    }

    @Test("the fast finish takes the distance asked for, and the plain long run (no hard step) is not chosen")
    func finishDistance() throws {
        let templates = [BuiltInWorkoutTemplates.longRun, BuiltInWorkoutTemplates.longRunFastFinish]
        for meters in [3_000.0, 6_500, 10_000] {
            guard case .fit(let choice) = fit(templates: templates, workDistance: meters) else { Issue.record("no fit"); return }
            #expect(choice.template.id == BuiltInWorkoutTemplates.longRunFastFinish.id)
            #expect(choice.values["finish"] == meters)
        }
    }

    @Test("a distance beyond the template's range is held to the range")
    func clamped() throws {
        guard case .fit(let choice) = fit(templates: [BuiltInWorkoutTemplates.longRunFastFinish], workDistance: 25_000) else { Issue.record("no fit"); return }
        #expect(choice.values["finish"] == 10_000)
    }

    @Test("the finish gives way when the run's time leaves no room: down to the template's own lower bound")
    func finishGivesWay() throws {
        let templates = [BuiltInWorkoutTemplates.longRunFastFinish]
        // 12 km of Zone 2 alone takes longer than this, so the finish is as short as the template allows.
        guard case .fit(let tight) = fit(templates: templates, workDistance: 10_000, targetSeconds: 3_000) else { Issue.record("no fit"); return }
        #expect(tight.values["finish"] == 1_000)
        // With room for part of it, the run takes the target and the finish is between its bounds.
        let estimator = WorkoutDurationEstimator()
        func seconds(finish: Double) throws -> TimeInterval {
            estimator.duration(for: try BuiltInWorkoutTemplates.longRunFastFinish.instantiate(values: ["distance": 12_000, "finish": finish]), athlete: athlete)
        }
        let target = (try seconds(finish: 1_000) + seconds(finish: 10_000)) / 2
        guard case .fit(let partial) = fit(templates: templates, workDistance: 10_000, targetSeconds: target) else { Issue.record("no fit"); return }
        let finish = try #require(partial.values["finish"])
        #expect(finish > 1_000 && finish < 10_000, "\(finish)")
        #expect(abs(partial.seconds - target) < 1, "\(partial.seconds) against \(target)")
        // With plenty of time the distance asked for is kept.
        guard case .fit(let ample) = fit(templates: templates, workDistance: 10_000, targetSeconds: 20_000) else { Issue.record("no fit"); return }
        #expect(ample.values["finish"] == 10_000)
    }

    @Test("a work length that is asked for wins over a work distance")
    func workLengthWins() throws {
        guard case .fit(let choice) = TemplateFitter.fit(
            profile: profile, targetSeconds: 6_000,
            prepared: TemplateFitter.prepare([BuiltInWorkoutTemplates.longRunFastFinish], athlete: athlete),
            workLength: 600, workDistance: 8_000, athlete: athlete
        ) else { Issue.record("no fit"); return }
        let finish = try #require(choice.values["finish"])
        #expect(finish < 8_000, "the finish is sized for 10 minutes, not 8 km: \(finish)")
    }

    @Test("a parameter in another unit than the goal's is left at its default")
    func unitMismatch() throws {
        let odd = WorkoutTemplate(
            name: "Finish in the wrong unit", sport: .running,
            parameters: [
                WorkoutTemplateParameter(key: "distance", name: "Zone 2 distance", unit: .meters, defaultValue: 16_000, range: 12_000...25_000),
                WorkoutTemplateParameter(key: "finish", name: "Finish", unit: .count, defaultValue: 2, range: 1...10),
            ],
            blocks: [
                TemplateBlock(steps: [TemplateStep(kind: .work, goal: .distance(.parameter("distance")), target: .heartRateZone(2))]),
                TemplateBlock(steps: [TemplateStep(kind: .work, goal: .distance(.parameter("finish")), target: .heartRateZone(3))]),
            ],
            sessionType: .long
        )
        guard case .fit(let choice) = fit(templates: [odd], workDistance: 8_000) else { Issue.record("no fit"); return }
        #expect(choice.values["finish"] == 2)
    }

    @Test("a time step gets the seconds the distance takes at the phase pace")
    func timeStep() throws {
        let phase = TemplateFitter.PhasePace(secondsPerKilometer: 300, paceModel: athlete.paceModel)
        let one = SessionProfile(sessionType: .interval, workDistance: 3_000...3_000, workCount: 1...1)
        let fit = TemplateFitter.fit(
            profile: one, targetSeconds: 3_000, prepared: TemplateFitter.prepare([BuiltInWorkoutTemplates.fastFinishRun], athlete: athlete), phase: phase,
            workDistance: 3_000, athlete: athlete
        )
        guard case .fit(let choice) = fit else { Issue.record("no fit"); return }
        #expect(choice.values["finish"] == 900, "3 km at 5:00/km is 15 minutes")
    }
}

@Suite("TemplateFitter at a phase pace")
struct TemplateFitterPhasePaceTests {
    private let athlete = AthleteProfile.fixture()
    private var pace: TemplateFitter.PhasePace {
        // 270 s/km is a zone 3 pace of the fixture athlete.
        .init(secondsPerKilometer: 270, paceModel: athlete.paceModel(asOf: Date(timeIntervalSince1970: 0)))
    }

    private func steady(_ name: String, minutes: Double) -> WorkoutTemplate {
        WorkoutTemplate(id: UUID(), name: name, sport: .running, parameters: [], blocks: [
            TemplateBlock(steps: [TemplateStep(kind: .work, goal: .time(.fixed(minutes * 60)), target: .heartRateZone(3))]),
        ], sessionType: .interval)
    }

    private func fit(_ templates: [WorkoutTemplate], seconds: TimeInterval, previous: [UUID] = []) -> String? {
        let result = TemplateFitter.fit(
            profile: SessionProfile(sessionType: .interval, raceTargetFraction: 1), targetSeconds: seconds,
            prepared: TemplateFitter.prepare(templates, athlete: athlete), phase: pace, previous: previous, athlete: athlete
        )
        guard case .fit(let choice) = result else { return nil }
        return choice.template.name
    }

    @Test("a workout with all its hard work at the pace is preferred to a mixed one, also by rotation")
    func pureIsPreferred() {
        let pure = steady("Steady", minutes: 43)
        #expect(fit([BuiltInWorkoutTemplates.mixedIntervalRun, pure], seconds: 2400) == "Steady")
        #expect(fit([BuiltInWorkoutTemplates.mixedIntervalRun, pure], seconds: 2400, previous: [pure.id]) == "Steady")
    }

    @Test("a pure workout that fits much worse does not displace a mixed one")
    func badlyFittingPureIsNotPreferred() {
        let long = steady("Long steady", minutes: 90)
        #expect(fit([BuiltInWorkoutTemplates.mixedIntervalRun, long], seconds: 2400) == BuiltInWorkoutTemplates.mixedIntervalRun.name)
    }

    @Test("a finish shortened to fit is rounded down to 500 m and no further")
    func shortenedFinishRounding() throws {
        let template = BuiltInWorkoutTemplates.longRunFastFinish
        var rounded: Set<Double> = []
        for target in stride(from: 4_800.0, through: 6_000, by: 150) {
            let result = TemplateFitter.fit(
                profile: SessionProfile(sessionType: .long, workCount: 1...1), targetSeconds: target,
                prepared: TemplateFitter.prepare([template], athlete: athlete), workDistance: 10_000, athlete: athlete
            )
            guard case .fit(let choice) = result else { Issue.record("no fit"); continue }
            let finish = try #require(choice.values["finish"])
            #expect(finish.truncatingRemainder(dividingBy: 500) == 0, "\(finish)")
            guard finish > 1_000, finish < 10_000 else { continue }
            rounded.insert(finish)
            // It fits its time, and 500 m more would not.
            func seconds(_ finish: Double) throws -> TimeInterval {
                var values = choice.values
                values["finish"] = finish
                return WorkoutDurationEstimator().duration(for: try template.instantiate(values: values), athlete: athlete)
            }
            #expect(try seconds(finish) <= target + 1)
            #expect(try seconds(finish + 500) > target)
        }
        #expect(!rounded.isEmpty)
    }
}
