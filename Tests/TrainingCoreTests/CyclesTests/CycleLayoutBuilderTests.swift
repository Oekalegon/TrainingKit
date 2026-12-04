import Foundation
import Testing
@testable import TrainingCore

@Suite("CycleLayoutBuilder")
struct CycleLayoutBuilderTests {
    let athlete = AthleteProfile.fixture()
    let builder = CycleLayoutBuilder()
    let raceDate = Date(timeIntervalSince1970: 1_700_000_000)

    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = athlete.timeZone
        return cal
    }

    private var macro: MacroTemplate {
        MacroTemplate(name: "Test Block", mesoBlocks: [
            MacroTemplate.MesoBlock(phase: .base, microCount: 4),
            MacroTemplate.MesoBlock(phase: .build, microCount: 4),
            MacroTemplate.MesoBlock(phase: .taper, microCount: 2),
        ])
    }
    private let meso = MesocycleTemplate.threeToOne // [.build, .build, .build, .recovery], 7-day micros

    private func race() -> Race {
        Race(name: "Goal Marathon", date: raceDate, priority: .primary, distanceMeters: 10_000)
    }

    /// The `start` that exactly fits the whole macro (10 micros × 7 days) ending on race day, with
    /// no trimming needed.
    private func exactStart(raceDay: Date) -> Date {
        let totalDays = 10 * meso.microLengthDays
        return calendar.date(byAdding: .day, value: -(totalDays - 1), to: raceDay)!
    }

    @Test("a full layout with room to spare has no gaps, no overlaps, and correct phases")
    func fullLayout() {
        let race = race()
        let raceDay = calendar.startOfDay(for: raceDate)
        let start = exactStart(raceDay: raceDay)

        let cycles = builder.layout(from: start, to: race, macro: macro, meso: meso, athlete: athlete)

        let macros = cycles.filter { $0.level == .macro }
        let mesos = cycles.filter { $0.level == .meso }
        let micros = cycles.filter { $0.level == .micro }
        #expect(macros.count == 1)
        #expect(mesos.count == 3)
        #expect(micros.count == 10)

        let sortedMicros = micros.sorted { $0.dateRange.lowerBound < $1.dateRange.lowerBound }
        #expect(sortedMicros.first?.dateRange.lowerBound == start)
        #expect(sortedMicros.last?.dateRange.upperBound == raceDay)
        for (earlier, later) in zip(sortedMicros, sortedMicros.dropFirst()) {
            let expectedNextStart = calendar.date(byAdding: .day, value: 1, to: earlier.dateRange.upperBound)!
            #expect(later.dateRange.lowerBound == expectedNextStart)
        }

        // The last micro overall holds race day and is a taper micro too; the one before it (also within the
        // taper block) has the taper role rather than cycling the build/recovery pattern. Both stay
        // in the block's own phase.
        #expect(sortedMicros.last?.loadRole == .taper)
        #expect(sortedMicros[sortedMicros.count - 2].loadRole == .taper)
        #expect(sortedMicros.suffix(2).allSatisfy { $0.phase == .taper })

        // Base and build blocks each restart the 3:1 pattern at their own boundary.
        #expect(sortedMicros[0..<4].map(\.loadRole) == [.build, .build, .build, .recovery])
        #expect(sortedMicros[4..<8].map(\.loadRole) == [.build, .build, .build, .recovery])
        // Phase comes from the block, not the pattern.
        #expect(sortedMicros[0..<4].allSatisfy { $0.phase == .base })
        #expect(sortedMicros[4..<8].allSatisfy { $0.phase == .build })

        let macroCycle = macros[0]
        #expect(macroCycle.dateRange == start...raceDay)
        #expect(macroCycle.targetRaceID == race.id)
        // The macro's own phase tracks whichever block it actually starts in.
        #expect(macroCycle.phase == .base)
        for meso in mesos {
            #expect(meso.parentID == macroCycle.id)
            #expect(meso.targetRaceID == race.id)
        }
        for micro in micros {
            #expect(mesos.contains { $0.id == micro.parentID })
            #expect(micro.targetRaceID == nil)
        }
    }

    @Test("start falling mid-meso trims only the oldest meso, not the whole layout")
    func trimsOldestMeso() {
        let race = race()
        let raceDay = calendar.startOfDay(for: raceDate)
        let exact = exactStart(raceDay: raceDay)
        let start = calendar.date(byAdding: .day, value: 3, to: exact)!

        let cycles = builder.layout(from: start, to: race, macro: macro, meso: meso, athlete: athlete)

        let micros = cycles.filter { $0.level == .micro }.sorted { $0.dateRange.lowerBound < $1.dateRange.lowerBound }
        #expect(micros.count == 10)
        #expect(micros.first?.dateRange.lowerBound == start)
        let firstMicroDaySpan = micros.first.flatMap {
            calendar.dateComponents([.day], from: $0.dateRange.lowerBound, to: $0.dateRange.upperBound).day
        }
        #expect(firstMicroDaySpan == 3) // 4 days inclusive, shorter than the usual 7
    }

    @Test("a race less than one meso away drops earlier blocks entirely rather than going negative")
    func raceLessThanOneMesoAway() {
        let race = race()
        let raceDay = calendar.startOfDay(for: raceDate)
        let start = calendar.date(byAdding: .day, value: -3, to: raceDay)!

        let cycles = builder.layout(from: start, to: race, macro: macro, meso: meso, athlete: athlete)

        let micros = cycles.filter { $0.level == .micro }
        let mesos = cycles.filter { $0.level == .meso }
        #expect(micros.count == 1)
        #expect(micros.first?.loadRole == .taper)
        #expect(micros.first?.dateRange == start...raceDay)
        #expect(mesos.count == 1)
        #expect(mesos.first?.phase == .taper)
        // The macro cycle's own phase must track the surviving start (.taper), not the original
        // template's first block (.base), which was dropped entirely.
        #expect(cycles.first { $0.level == .macro }?.phase == .taper)
        for cycle in cycles {
            #expect(cycle.dateRange.lowerBound <= cycle.dateRange.upperBound)
        }
    }

    @Test("start exactly on race day produces a single one-day race micro")
    func startEqualsRaceDay() {
        let race = race()
        let raceDay = calendar.startOfDay(for: raceDate)

        let cycles = builder.layout(from: raceDay, to: race, macro: macro, meso: meso, athlete: athlete)

        let micros = cycles.filter { $0.level == .micro }
        #expect(micros.count == 1)
        #expect(micros.first?.dateRange == raceDay...raceDay)
        #expect(micros.first?.loadRole == .taper)
    }

    @Test("a race date before start returns no cycles")
    func raceBeforeStartReturnsEmpty() {
        let race = race()
        let start = calendar.date(byAdding: .day, value: 1, to: raceDate)!

        let cycles = builder.layout(from: start, to: race, macro: macro, meso: meso, athlete: athlete)

        #expect(cycles.isEmpty)
    }

    @Test("an empty macro template returns no cycles")
    func emptyMacroReturnsEmpty() {
        let emptyMacro = MacroTemplate(name: "Empty", mesoBlocks: [])

        let cycles = builder.layout(from: raceDate, to: race(), macro: emptyMacro, meso: meso, athlete: athlete)

        #expect(cycles.isEmpty)
    }

    @Test("the layout satisfies CycleStore's nesting and overlap invariants")
    func layoutSatisfiesCycleStoreInvariants() async throws {
        let race = race()
        let raceDay = calendar.startOfDay(for: raceDate)
        let start = exactStart(raceDay: raceDay)

        let cycles = builder.layout(from: start, to: race, macro: macro, meso: meso, athlete: athlete)

        let store = InMemoryStore()
        try await store.upsert(cycles)
    }

    @Test("microcycles(from:to:macro:meso:athlete:) previews the same weeks layout(...) commits")
    func microcyclesMatchesLayout() {
        let race = race()
        let raceDay = calendar.startOfDay(for: raceDate)
        let start = exactStart(raceDay: raceDay)

        let micros = builder.microcycles(from: start, to: race, macro: macro, meso: meso, athlete: athlete)
        let cycles = builder.layout(from: start, to: race, macro: macro, meso: meso, athlete: athlete)
        let microCycles = cycles.filter { $0.level == .micro }.sorted { $0.dateRange.lowerBound < $1.dateRange.lowerBound }

        #expect(micros.count == 10)
        #expect(micros.map(\.dateRange) == microCycles.map(\.dateRange))
        #expect(micros.map(\.phase) == microCycles.map(\.phase))
        #expect(micros.map(\.loadRole) == microCycles.map(\.loadRole))
        #expect(micros.last?.loadRole == .taper)
        #expect(micros.map(\.id) == micros.map(\.dateRange.lowerBound))
    }

    @Test("microcycles(from:to:macro:meso:athlete:) is empty when race is before start")
    func microcyclesEmptyWhenRaceBeforeStart() {
        let race = race()
        let start = calendar.date(byAdding: .day, value: 1, to: raceDate)!

        let micros = builder.microcycles(from: start, to: race, macro: macro, meso: meso, athlete: athlete)

        #expect(micros.isEmpty)
    }

    @Test("a non-positive microLengthDays returns no cycles rather than crashing")
    func nonPositiveMicroLengthDaysReturnsEmpty() {
        let race = race()
        let start = calendar.date(byAdding: .day, value: -30, to: raceDate)!
        let zeroLength = MesocycleTemplate(name: "zero", microRoles: [.build], microLengthDays: 0)
        let negativeLength = MesocycleTemplate(name: "negative", microRoles: [.build], microLengthDays: -7)

        #expect(builder.layout(from: start, to: race, macro: macro, meso: zeroLength, athlete: athlete).isEmpty)
        #expect(builder.layout(from: start, to: race, macro: macro, meso: negativeLength, athlete: athlete).isEmpty)
        #expect(builder.microcycles(from: start, to: race, macro: macro, meso: zeroLength, athlete: athlete).isEmpty)
    }

    @Test("a non-positive microLengthDays in a block's own pattern override also returns no cycles")
    func nonPositiveMicroLengthDaysInBlockOverrideReturnsEmpty() {
        let race = race()
        let start = calendar.date(byAdding: .day, value: -30, to: raceDate)!
        let badOverride = MesocycleTemplate(name: "bad", microRoles: [.build], microLengthDays: 0)
        let macroWithBadOverride = MacroTemplate(name: "Bad Override", mesoBlocks: [
            MacroTemplate.MesoBlock(phase: .base, microCount: 4, pattern: badOverride),
        ])

        #expect(builder.layout(from: start, to: race, macro: macroWithBadOverride, meso: meso, athlete: athlete).isEmpty)
    }

    @Test("a bad pattern on a disabled (microCount <= 0) block doesn't invalidate an otherwise-valid layout")
    func disabledBlockWithBadPatternIsIgnored() {
        let race = race()
        let raceDay = calendar.startOfDay(for: raceDate)
        let badPattern = MesocycleTemplate(name: "bad", microRoles: [.build], microLengthDays: 0)
        let macroWithDisabledBlock = MacroTemplate(name: "Test", mesoBlocks: [
            MacroTemplate.MesoBlock(phase: .peak, microCount: 0, pattern: badPattern), // disabled, shouldn't matter
            MacroTemplate.MesoBlock(phase: .build, microCount: 4),
        ])
        let start = calendar.date(byAdding: .day, value: -27, to: raceDay)!

        let cycles = builder.layout(from: start, to: race, macro: macroWithDisabledBlock, meso: meso, athlete: athlete)

        let micros = cycles.filter { $0.level == .micro }
        #expect(micros.count == 4)
        #expect(!cycles.contains { $0.phase == .peak })
    }

    @Test("two consecutive same-phase blocks produce two separate meso-level cycles, not one merged one")
    func consecutiveSamePhaseBlocksStaySeparate() {
        let race = race()
        let raceDay = calendar.startOfDay(for: raceDate)
        let twoBaseBlocks = MacroTemplate(name: "Two Base Blocks", mesoBlocks: [
            MacroTemplate.MesoBlock(phase: .base, microCount: 4),
            MacroTemplate.MesoBlock(phase: .base, microCount: 4),
            MacroTemplate.MesoBlock(phase: .taper, microCount: 2),
        ])
        let totalDays = 10 * meso.microLengthDays
        let start = calendar.date(byAdding: .day, value: -(totalDays - 1), to: raceDay)!

        let cycles = builder.layout(from: start, to: race, macro: twoBaseBlocks, meso: meso, athlete: athlete)

        let mesos = cycles.filter { $0.level == .meso }.sorted { $0.dateRange.lowerBound < $1.dateRange.lowerBound }
        #expect(mesos.count == 3)
        #expect(mesos.map(\.phase) == [.base, .base, .taper])
        // Distinct cycles, each with its own id and its own contiguous, non-overlapping range.
        #expect(Set(mesos.map(\.id)).count == 3)
        #expect(mesos[0].dateRange.upperBound < mesos[1].dateRange.lowerBound)
        let expectedSecondStart = calendar.date(byAdding: .day, value: 1, to: mesos[0].dateRange.upperBound)!
        #expect(mesos[1].dateRange.lowerBound == expectedSecondStart)

        let micros = cycles.filter { $0.level == .micro }
        #expect(micros.filter { $0.parentID == mesos[0].id }.count == 4)
        #expect(micros.filter { $0.parentID == mesos[1].id }.count == 4)
    }

    @Test("a block's own pattern override lets one layout mix e.g. 2:1 and 3:1")
    func mixedPatternsPerBlock() {
        let race = race()
        let raceDay = calendar.startOfDay(for: raceDate)
        let mixedMacro = MacroTemplate(name: "Mixed", mesoBlocks: [
            MacroTemplate.MesoBlock(phase: .base, microCount: 6, pattern: .twoToOne),
            MacroTemplate.MesoBlock(phase: .build, microCount: 4), // no override -> falls back to the default `meso` parameter
            MacroTemplate.MesoBlock(phase: .taper, microCount: 1),
        ])
        let totalDays = 11 * meso.microLengthDays
        let start = calendar.date(byAdding: .day, value: -(totalDays - 1), to: raceDay)!

        let cycles = builder.layout(from: start, to: race, macro: mixedMacro, meso: meso, athlete: athlete)

        let micros = cycles.filter { $0.level == .micro }.sorted { $0.dateRange.lowerBound < $1.dateRange.lowerBound }
        #expect(micros.count == 11)
        // Base block uses its own 2:1 override, restarting at its own boundary.
        #expect(micros[0..<6].map(\.loadRole) == [.build, .build, .recovery, .build, .build, .recovery])
        // Build block has no override, so it falls back to the default 3:1 `meso` parameter.
        #expect(micros[6..<10].map(\.loadRole) == [.build, .build, .build, .recovery])
        // The taper block's one micro is always the forced race micro, regardless of pattern.
        #expect(micros[10].loadRole == .taper)
    }

    /// The roles of each meso-cycle of a layout of one base block of `microCount` micros and the race micro, as "BBR".
    private func mesos(_ microCount: Int, pattern: MesocycleTemplate, startingLate: Int = 0) -> [String] {
        let race = race()
        let raceDay = calendar.startOfDay(for: raceDate)
        let macro = MacroTemplate(name: "Split", mesoBlocks: [
            .init(phase: .base, microCount: microCount), .init(phase: .taper, microCount: 1),
        ])
        let start = calendar.date(byAdding: .day, value: -(7 * (microCount + 1 - startingLate) - 1), to: raceDay)!
        let cycles = builder.layout(from: start, to: race, macro: macro, meso: pattern, athlete: athlete)
        return cycles.filter { $0.level == .meso && $0.phase == .base }
            .sorted { $0.dateRange.lowerBound < $1.dateRange.lowerBound }
            .map { meso in
                cycles.filter { $0.parentID == meso.id }.sorted { $0.dateRange.lowerBound < $1.dateRange.lowerBound }
                    .map { $0.loadRole == .recovery ? "R" : "B" }.joined()
            }
    }

    @Test("a block is split into meso-cycles of a 2:1 pattern that each end in recovery", arguments: [
        (1, ["B"]), (2, ["BR"]), (3, ["BBR"]), (4, ["BR", "BR"]), (5, ["BBR", "BR"]), (6, ["BBR", "BBR"]),
        (7, ["BBR", "BR", "BR"]), (8, ["BBR", "BBR", "BR"]), (9, ["BBR", "BBR", "BBR"]),
    ])
    func splitTwoToOne(microCount: Int, expected: [String]) {
        #expect(mesos(microCount, pattern: .twoToOne) == expected)
    }

    @Test("a block is split into meso-cycles no longer than a 3:1 pattern", arguments: [
        (3, ["BBR"]), (4, ["BBBR"]), (5, ["BBR", "BR"]), (6, ["BBR", "BBR"]), (7, ["BBBR", "BBR"]), (10, ["BBBR", "BBR", "BBR"]),
    ])
    func splitThreeToOne(microCount: Int, expected: [String]) {
        #expect(mesos(microCount, pattern: .threeToOne) == expected)
    }

    @Test("a one-micro meso of a two-micro pattern is a build micro and goes first")
    func splitOneToOne() {
        let oneToOne = MesocycleTemplate(name: "1:1", microRoles: [.build, .recovery])
        #expect(mesos(5, pattern: oneToOne) == ["B", "BR", "BR"])
    }

    @Test("a pattern that does not end in recovery leaves the block as one meso-cycle")
    func linearIsNotSplit() {
        #expect(mesos(5, pattern: .linear) == ["BBBBB"])
        let early = MesocycleTemplate(name: "early", microRoles: [.build, .recovery, .build])
        #expect(mesos(5, pattern: early) == ["BRBBR"])
    }

    @Test("a block trimmed by a late start is split over the micros that are left")
    func trimmedBlockIsSplit() {
        // 7 micros of base, of which the oldest two do not fit: 5 are split, not the full 7.
        #expect(mesos(7, pattern: .twoToOne, startingLate: 2) == ["BBR", "BR"])
    }

    @Test("meso-cycles tile their phase and keep its phase")
    func splitMesosTileTheLayout() async throws {
        let raceDay = calendar.startOfDay(for: raceDate)
        let start = calendar.date(byAdding: .day, value: -(7 * 10 - 1), to: raceDay)!

        let cycles = builder.layout(from: start, to: race(), macro: macro, meso: .twoToOne, athlete: athlete)

        let mesos = cycles.filter { $0.level == .meso }.sorted { $0.dateRange.lowerBound < $1.dateRange.lowerBound }
        #expect(mesos.map(\.phase) == [.base, .base, .build, .build, .taper])
        #expect(mesos.map(\.name) == (1...5).map { "Test Block Meso \($0)" })
        #expect(mesos.first?.dateRange.lowerBound == start)
        #expect(mesos.last?.dateRange.upperBound == raceDay)
        for (earlier, later) in zip(mesos, mesos.dropFirst()) {
            #expect(later.dateRange.lowerBound == calendar.date(byAdding: .day, value: 1, to: earlier.dateRange.upperBound)!)
        }
        try await InMemoryStore().upsert(cycles)
    }

    @Test("a micro-cycle stored before blocks were split decodes into the first meso-cycle")
    func legacyMicrocycleDecodes() throws {
        let micro = Microcycle(dateRange: raceDate...raceDate, phase: .base, loadRole: .build, mesoBlockIndex: 2, mesoIndex: 1)
        let data = try JSONEncoder().encode(micro)
        #expect(try JSONDecoder().decode(Microcycle.self, from: data) == micro)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["mesoIndex"] = nil
        let legacy = try JSONDecoder().decode(Microcycle.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(legacy.mesoIndex == 0)
        #expect(legacy.mesoBlockIndex == 2)
    }
}
