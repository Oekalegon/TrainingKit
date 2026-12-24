import Foundation
import Testing
@testable import TrainingCore

@Suite("LeadTimeCompromiser")
struct LeadTimeCompromiserTests {
    /// Without the base floor, so the fixtures' four-micro base stays; the floor has its own tests.
    private let compromiser = LeadTimeCompromiser(minimumBaseDays: 0)
    private let wantsConditioning = PlanPreferences(includeConditioning: true)

    /// conditioning 2, base 4, structural 6, specific 6, taper 2: 20 micros.
    private let triphasic = MacroTemplate(name: "Triphasic", mesoBlocks: [
        .init(phase: .conditioning, microCount: 2),
        .init(phase: .base, microCount: 4),
        .init(phase: .structural, microCount: 6),
        .init(phase: .specific, microCount: 6),
        .init(phase: .taper, microCount: 2),
    ])

    /// base 4, build 6, peak 4, taper 2: 16 micros.
    private let polarized = MacroTemplate(name: "Polarized", mesoBlocks: [
        .init(phase: .base, microCount: 4),
        .init(phase: .build, microCount: 6),
        .init(phase: .peak, microCount: 4),
        .init(phase: .taper, microCount: 2),
    ])

    private func adjust(
        _ macro: MacroTemplate,
        _ paradigm: TrainingParadigm = .triphasic,
        micros: Int,
        length: Int = 7,
        extraDays: Int = 0,
        preferences: PlanPreferences,
        using compromiser: LeadTimeCompromiser? = nil
    ) throws -> LeadTimeAdjustment {
        try (compromiser ?? self.compromiser).adjust(macro, paradigm: paradigm, leadTimeDays: micros * length + extraDays, microLengthDays: length, preferences: preferences)
    }

    private func counts(_ adjustment: LeadTimeAdjustment) -> [String: Int] {
        Dictionary(adjustment.macro.mesoBlocks.map { ($0.phase.id, $0.microCount) }, uniquingKeysWith: +)
    }

    @Test("a lead time that fits leaves the macro and reports nothing")
    func fullLeadTime() throws {
        let result = try adjust(triphasic, micros: 20, preferences: wantsConditioning)

        #expect(result.macro == triphasic)
        #expect(result.compromises.isEmpty)
        #expect(try adjust(triphasic, micros: 30, preferences: wantsConditioning).macro == triphasic)
    }

    @Test("without the conditioning preference the phase is left out, and that is not a compromise")
    func conditioningOptedOut() throws {
        let result = try adjust(triphasic, micros: 20, preferences: PlanPreferences())

        #expect(counts(result)["conditioning"] == nil)
        #expect(result.macro.mesoBlocks.map(\.phase) == [.base, .structural, .specific, .taper])
        #expect(result.compromises.isEmpty)
    }

    @Test("conditioning goes first and reports the overridden preference")
    func conditioningDropped() throws {
        let result = try adjust(triphasic, micros: 18, preferences: wantsConditioning)

        #expect(result.macro.mesoBlocks.map(\.phase) == [.base, .structural, .specific, .taper])
        #expect(result.compromises == [
            LeadTimeCompromise(action: .phaseDropped(.conditioning), reason: .leadTimeTooShort(availableMicros: 18, neededMicros: 20)),
        ])
        #expect(result.compromises[0].overriddenPreference == .includeConditioning)
    }

    @Test("structural is dropped next")
    func structuralDropped() throws {
        let result = try adjust(triphasic, micros: 12, preferences: wantsConditioning)

        #expect(counts(result) == ["base": 4, "specific": 6, "taper": 2])
        #expect(result.compromises.map(\.action) == [.phaseDropped(.conditioning), .phaseDropped(.structural)])
        #expect(result.compromises[1].reason == .leadTimeTooShort(availableMicros: 12, neededMicros: 18))
        #expect(result.compromises[1].overriddenPreference == nil)
    }

    @Test("specific is shortened after structural, base kept")
    func specificShortened() throws {
        let result = try adjust(triphasic, micros: 10, preferences: PlanPreferences())

        #expect(counts(result) == ["base": 4, "specific": 4, "taper": 2])
        #expect(result.compromises.map(\.action) == [
            .phaseDropped(.structural),
            .phaseShortened(.specific, fromMicros: 6, toMicros: 4),
        ])
    }

    @Test("specific stops at the minimum, then the oldest blocks are trimmed")
    func oldestTrimmed() throws {
        let result = try adjust(triphasic, micros: 5, preferences: PlanPreferences())

        #expect(counts(result) == ["base": 2, "specific": 1, "taper": 2])
        #expect(result.compromises.map(\.action) == [
            .phaseDropped(.structural),
            .phaseShortened(.specific, fromMicros: 6, toMicros: 1),
            .oldestPhaseTrimmed(.base, fromMicros: 4, toMicros: 2),
        ])
        #expect(result.macro.mesoBlocks.reduce(0) { $0 + $1.microCount } == 5)
    }

    @Test("a trimmed block that is cut to nothing is removed")
    func trimmedToNothing() throws {
        let result = try adjust(triphasic, micros: 3, preferences: PlanPreferences())

        #expect(result.macro.mesoBlocks.map(\.phase) == [.specific, .taper])
        #expect(result.compromises.last?.action == .oldestPhaseTrimmed(.base, fromMicros: 4, toMicros: 0))
    }

    @Test("the taper plus the shortest specific is the limit; below it there is no plan")
    func belowMinimum() throws {
        #expect(try adjust(triphasic, micros: 3, preferences: PlanPreferences()).macro.mesoBlocks.map(\.microCount) == [1, 2])
        #expect(throws: LeadTimeError.leadTimeTooShort(availableMicros: 2, requiredMicros: 3)) {
            try adjust(triphasic, micros: 2, preferences: PlanPreferences())
        }
        #expect(throws: LeadTimeError.leadTimeTooShort(availableMicros: 0, requiredMicros: 3)) {
            try adjust(triphasic, micros: 0, preferences: PlanPreferences())
        }
    }

    @Test("the minimum is a parameter and never negative")
    func minimumParameter() throws {
        let strict = LeadTimeCompromiser(minimumShortenedMicros: 3, minimumBaseDays: 0)

        #expect(try adjust(triphasic, micros: 6, preferences: PlanPreferences(), using: strict).macro.mesoBlocks.map(\.microCount) == [4, 2])
        #expect(throws: LeadTimeError.leadTimeTooShort(availableMicros: 4, requiredMicros: 5)) {
            try adjust(triphasic, micros: 4, preferences: PlanPreferences(), using: strict)
        }
        #expect(LeadTimeCompromiser(minimumShortenedMicros: -2).minimumShortenedMicros == 0)
        #expect(try adjust(triphasic, micros: 2, preferences: PlanPreferences(), using: LeadTimeCompromiser(minimumShortenedMicros: 0)).macro.mesoBlocks.map(\.phase) == [.taper])
    }

    @Test("micro length turns days into whole micros; the remainder is not planned", arguments: [7, 10, 14])
    func microLengths(length: Int) throws {
        let result = try adjust(triphasic, micros: 12, length: length, extraDays: length - 1, preferences: PlanPreferences())

        #expect(counts(result) == ["base": 4, "specific": 6, "taper": 2])
        #expect(result.compromises.map(\.action) == [.phaseDropped(.structural)])
        #expect(result.compromises[0].reason == .leadTimeTooShort(availableMicros: 12, neededMicros: 18))
        #expect(try adjust(triphasic, micros: 12, length: length, preferences: PlanPreferences()).macro == result.macro)
    }

    @Test("polarized drops build before shortening peak, then trims the oldest blocks")
    func polarizedShortensPeak() throws {
        let dropped = try adjust(polarized, .polarized8020, micros: 14, preferences: PlanPreferences())
        #expect(counts(dropped) == ["base": 4, "peak": 4, "taper": 2])
        #expect(dropped.compromises.map(\.action) == [.phaseDropped(.build)])

        let trimmed = try adjust(polarized, .polarized8020, micros: 6, preferences: PlanPreferences())
        #expect(counts(trimmed) == ["base": 3, "peak": 1, "taper": 2])
        #expect(trimmed.compromises.map(\.action) == [
            .phaseDropped(.build),
            .phaseShortened(.peak, fromMicros: 4, toMicros: 1),
            .oldestPhaseTrimmed(.base, fromMicros: 4, toMicros: 3),
        ])
    }

    @Test("a paradigm without a shortenable phase drops build, then trims the oldest blocks, keeping the taper")
    func noShortenablePhase() throws {
        let paradigm = TrainingParadigm(name: "Plain", phases: [.base, .build, .peak, .taper])
        let result = try adjust(polarized, paradigm, micros: 5, preferences: PlanPreferences())

        #expect(counts(result) == ["peak": 3, "taper": 2])
        #expect(result.compromises.map(\.action) == [
            .phaseDropped(.build),
            .oldestPhaseTrimmed(.base, fromMicros: 4, toMicros: 0),
            .oldestPhaseTrimmed(.peak, fromMicros: 4, toMicros: 3),
        ])
        #expect(throws: LeadTimeError.leadTimeTooShort(availableMicros: 1, requiredMicros: 2)) {
            try adjust(polarized, paradigm, micros: 1, preferences: PlanPreferences())
        }
    }

    @Test("race counts as taper and is never cut")
    func raceIsTaper() throws {
        let macro = MacroTemplate(name: "Race", mesoBlocks: [.init(phase: .base, microCount: 4), .init(phase: .taper, microCount: 1), .init(phase: .race, microCount: 1)])

        let result = try adjust(macro, TrainingParadigm(name: "Plain"), micros: 3, preferences: PlanPreferences())

        #expect(counts(result) == ["base": 1, "taper": 1, "race": 1])
    }

    @Test("two blocks of the shortenable phase are shortened earliest first")
    func twoShortenableBlocks() throws {
        let macro = MacroTemplate(name: "Split", mesoBlocks: [.init(phase: .specific, microCount: 3), .init(phase: .base, microCount: 2), .init(phase: .specific, microCount: 3), .init(phase: .taper, microCount: 1)])

        let result = try adjust(macro, micros: 6, preferences: PlanPreferences())

        #expect(result.macro.mesoBlocks.map(\.microCount) == [0, 2, 3, 1].filter { $0 > 0 })
        #expect(result.macro.mesoBlocks.map(\.phase) == [.base, .specific, .taper])
        #expect(result.compromises.map(\.action) == [.phaseShortened(.specific, fromMicros: 6, toMicros: 3)])
    }

    /// The macro the app asks for: base takes what the fixed phases leave.
    private func leftoverBase(_ micros: Int) -> MacroTemplate {
        let base = max(micros - 13, 0)
        let blocks: [MacroTemplate.MesoBlock] = [
            .init(phase: .base, microCount: base),
            .init(phase: .structural, microCount: 6),
            .init(phase: .specific, microCount: 6),
            .init(phase: .taper, microCount: 1),
        ]
        return MacroTemplate(name: "Triphasic", mesoBlocks: blocks.filter { $0.microCount > 0 })
    }

    @Test("structural is dropped when base would be under six weeks, and base takes its micros", arguments: [
        (13, 6), (14, 7), (18, 11),
    ])
    func shortBaseDropsStructural(micros: Int, base: Int) throws {
        let result = try adjust(leftoverBase(micros), micros: micros, preferences: PlanPreferences(), using: LeadTimeCompromiser())

        #expect(counts(result) == ["base": base, "specific": 6, "taper": 1])
        #expect(result.macro.mesoBlocks.first?.phase == .base)
        #expect(result.compromises == [
            LeadTimeCompromise(action: .phaseDropped(.structural), reason: .leadTimeTooShort(availableMicros: micros, neededMicros: 19)),
        ])
    }

    @Test("a six-week base keeps structural")
    func sixWeekBaseKeepsStructural() throws {
        let result = try adjust(leftoverBase(19), micros: 19, preferences: PlanPreferences(), using: LeadTimeCompromiser())

        #expect(result.macro == leftoverBase(19))
        #expect(result.compromises.isEmpty)
    }

    @Test("a lead time too short for structural still gets a base", arguments: [(9, 2), (12, 5)])
    func freedMicrosGoToBase(micros: Int, base: Int) throws {
        let result = try adjust(leftoverBase(micros), micros: micros, preferences: PlanPreferences(), using: LeadTimeCompromiser())

        #expect(counts(result) == ["base": base, "specific": 6, "taper": 1])
    }

    @Test("a single freed micro joins the next phase instead of being a phase of its own")
    func singleFreedMicro() throws {
        let result = try adjust(leftoverBase(8), micros: 8, preferences: PlanPreferences(), using: LeadTimeCompromiser())

        #expect(counts(result) == ["specific": 7, "taper": 1])
    }

    @Test("polarized drops build when base would be under six weeks", arguments: [(10, 6), (14, 10)])
    func shortBaseDropsBuild(micros: Int, base: Int) throws {
        let macro = MacroTemplate(name: "Polarized", mesoBlocks: [
            .init(phase: .base, microCount: micros - 9),
            .init(phase: .build, microCount: 5),
            .init(phase: .peak, microCount: 3),
            .init(phase: .taper, microCount: 1),
        ])

        let result = try adjust(macro, .polarized8020, micros: micros, preferences: PlanPreferences(), using: LeadTimeCompromiser())

        #expect(counts(result) == ["base": base, "peak": 3, "taper": 1])
        #expect(result.compromises.map(\.action) == [.phaseDropped(.build)])
    }

    @Test("an empty macro stays empty")
    func emptyMacro() throws {
        let result = try adjust(MacroTemplate(name: "Empty", mesoBlocks: []), micros: 0, preferences: PlanPreferences())

        #expect(result.macro.mesoBlocks.isEmpty)
        #expect(result.compromises.isEmpty)
    }

    @Test("bad inputs throw")
    func invalidInput() {
        #expect(throws: LeadTimeError.invalidMicroLength) {
            try compromiser.adjust(triphasic, paradigm: .triphasic, leadTimeDays: 70, microLengthDays: 0, preferences: PlanPreferences())
        }
        #expect(throws: LeadTimeError.negativeLeadTime) {
            try compromiser.adjust(triphasic, paradigm: .triphasic, leadTimeDays: -1, microLengthDays: 7, preferences: PlanPreferences())
        }
    }

    @Test("an adjusted macro lays out from the race back without further trimming")
    func laysOut() throws {
        let athlete = AthleteProfile.fixture()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = athlete.timeZone
        let raceDate = calendar.date(from: DateComponents(year: 2027, month: 4, day: 25))!
        let race = Race(name: "Marathon", date: raceDate, priority: .primary, distanceMeters: 42_195)
        let start = calendar.date(byAdding: .day, value: -(10 * 7 - 1), to: raceDate)!
        let adjusted = try adjust(triphasic, micros: 10, preferences: PlanPreferences())

        let micros = CycleLayoutBuilder().microcycles(from: start, to: race, macro: adjusted.macro, meso: MesocycleTemplate(name: "3:1", microRoles: [.build], microLengthDays: 7), athlete: athlete)

        #expect(micros.count == 10)
        #expect(micros.first?.dateRange.lowerBound == calendar.startOfDay(for: start))
    }

    @Test("compromises round-trip")
    func codable() throws {
        let result = try adjust(triphasic, micros: 5, preferences: wantsConditioning)

        let decoded = try JSONDecoder().decode(LeadTimeAdjustment.self, from: JSONEncoder().encode(result))

        #expect(decoded == result)
    }
}

@Suite("includeConditioning and shortenablePhase")
struct ConditioningSettingTests {
    @Test("includeConditioning defaults to false and round-trips")
    func preference() throws {
        #expect(PlanPreferences().includeConditioning == false)
        let preferences = PlanPreferences(includeConditioning: true)

        let decoded = try JSONDecoder().decode(PlanPreferences.self, from: JSONEncoder().encode(preferences))

        #expect(decoded == preferences)
    }

    @Test("a stored payload without it, or with a bad value, reads as false")
    func legacyPreferences() throws {
        #expect(try JSONDecoder().decode(PlanPreferences.self, from: Data(#"{"runAvailability":{}}"#.utf8)).includeConditioning == false)
        #expect(try JSONDecoder().decode(PlanPreferences.self, from: Data(#"{"includeConditioning":"yes"}"#.utf8)).includeConditioning == false)
    }

    @Test("the built-in paradigms name their shortenable phase; stored paradigms without it decode to none")
    func paradigm() throws {
        #expect(TrainingParadigm.triphasic.shortenablePhase == .specific)
        #expect(TrainingParadigm.polarized8020.shortenablePhase == .peak)
        #expect(try JSONDecoder().decode(TrainingParadigm.self, from: Data(#"{"name":"Old"}"#.utf8)).shortenablePhase == nil)
        let decoded = try JSONDecoder().decode(TrainingParadigm.self, from: JSONEncoder().encode(TrainingParadigm.triphasic))
        #expect(decoded == .triphasic)
    }
}
