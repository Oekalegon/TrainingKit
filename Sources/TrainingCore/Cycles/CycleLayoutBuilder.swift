import Foundation

/// Lays out a macrocycle backwards from a race date, so the user doesn't have to place every
/// micro-cycle by hand.
///
/// The algorithm works backwards from `race.date`:
/// 1. Every micro takes its block's ``CyclePhase``; the load role says how hard it is.
/// 2. The very last micro (the one covering race day itself, which is its last day) has role
///    `.taper`: there is no separate race role, the race ends the taper.
/// 3. Every other micro in a `.taper`- or `.race`-phase ``MacroTemplate/MesoBlock`` has role
///    `.taper`.
///    Taper and race blocks are recognised by the built-in `.taper` and `.race` phases only; a
///    paradigm's differently named taper phase is laid out like any other block.
/// 4. Every other block is split into meso-cycles that each end in recovery, none longer than its
///    pattern (see below). The pattern is `meso`, unless the block sets its own
///    ``MacroTemplate/MesoBlock/pattern``, so a single layout can mix e.g. a "2:1" base phase with a
///    "3:1" build phase.
/// 5. Filling continues backward through every block in `macro.mesoBlocks` until reaching `from`.
///    If `from` falls in the middle of the oldest surviving block, that block (and only that one)
///    is trimmed short rather than starting before `from`; if `from` falls so close to the race
///    that some of the oldest blocks wouldn't fit at all, they're dropped entirely instead of
///    producing a negative- or zero-length cycle — e.g. a race one week away with a multi-month
///    macro template still lays out cleanly as just the trimmed taper block plus the race micro.
///
/// ## Splitting a block into meso-cycles
///
/// A block of `n` micros with a pattern of `p` micros that ends in `.recovery` gets the fewest
/// meso-cycles that fit, `n / p` rounded up, with lengths as equal as possible, the longer ones
/// first. A meso shorter than the pattern takes the end of it, so it still ends in recovery. With
/// "2:1" (B = build, R = recovery):
///
/// | micros | meso-cycles |
/// |---|---|
/// | 3 | BBR |
/// | 4 | BR, BR |
/// | 5 | BBR, BR |
/// | 6 | BBR, BBR |
/// | 7 | BBR, BR, BR |
///
/// A meso of one micro is a build micro, and goes first, so that the block still ends in recovery
/// (only a two-micro pattern has these; a one-micro block is a single build micro). `n` counts the
/// micros left after trimming to `from`.
///
/// Taper and race blocks, and blocks whose pattern does not end in `.recovery` (such as
/// ``MesocycleTemplate/linear``), are one meso-cycle each; the latter cycle the pattern's roles from
/// the block's start.
///
/// For races besides this one, see ``KeyRaceLayout``.
///
/// In MVP 1 this is invoked directly by the user ("lay out a 3:1 block from today to this race");
/// MVP 2's plan generator calls the same builder and then fills each micro with `[PlannedActivity]`.
public struct CycleLayoutBuilder: Sendable {
    /// Creates a cycle layout builder.
    public init() {}

    /// Computes the week-by-week phase progression from `start` through `race.date`, without
    /// minting any `TrainingCycle`/`UUID` values — useful for previewing or letting the user tweak
    /// a layout before committing it via ``layout(from:to:macro:meso:athlete:)``.
    ///
    /// - Parameters:
    ///   - start: The earliest day the layout may begin, in the athlete's timezone. The actual
    ///     layout may begin later than this if `macro`'s total length is shorter than the span to
    ///     `race.date`, and a block may be trimmed or dropped if it's longer (see the type's
    ///     documentation).
    ///   - race: The race the layout tapers into.
    ///   - macro: The ordered phase/length structure to fill backward from the race.
    ///   - meso: The default build/recovery pattern applied within every non-taper, non-race block
    ///     that doesn't set its own ``MacroTemplate/MesoBlock/pattern``. Every pattern actually
    ///     used (this one, and any per-block overrides) must have a positive `microLengthDays`.
    ///   - athlete: Supplies the timezone used for all day-granular boundaries.
    /// - Returns: One ``Microcycle`` per surviving micro, oldest first. Empty if `macro` has no
    ///   blocks, if any pattern in use has a non-positive `microLengthDays`, or if `race.date` is
    ///   before `start`.
    public func microcycles(
        from start: Date,
        to race: Race,
        macro: MacroTemplate,
        meso: MesocycleTemplate,
        athlete: AthleteProfile
    ) -> [Microcycle] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = athlete.timeZone

        let startDay = calendar.startOfDay(for: start)
        let raceDay = calendar.startOfDay(for: race.date)

        guard !macro.mesoBlocks.isEmpty else {
            Logging.series.warning("CycleLayoutBuilder.microcycles(from:to:macro:meso:athlete:) called with an empty macro template; returning none")
            return []
        }
        // Only blocks that will actually produce micros need a valid pattern — a microCount <= 0
        // block is effectively disabled, so a stray bad pattern left on it shouldn't invalidate an
        // otherwise-valid layout.
        guard macro.mesoBlocks.allSatisfy({ $0.microCount <= 0 || ($0.pattern ?? meso).microLengthDays > 0 }) else {
            Logging.series.warning("CycleLayoutBuilder.microcycles(from:to:macro:meso:athlete:) called with a non-positive microLengthDays in some block's pattern; returning none")
            return []
        }
        guard raceDay >= startDay else {
            Logging.series.warning("CycleLayoutBuilder.microcycles(from:to:macro:meso:athlete:) called with race date before start; returning none")
            return []
        }

        let slots = microSlots(macro: macro, meso: meso, startDay: startDay, raceDay: raceDay, calendar: calendar)
        return trimmed(micros: slots, toStartOn: startDay)
    }

    /// Lays out one macrocycle, its mesocycles, and their micro-cycles from `start` through
    /// `race.date`.
    ///
    /// - Parameters:
    ///   - start: The earliest day the layout may begin; see ``microcycles(from:to:macro:meso:athlete:)``.
    ///   - race: The race the layout tapers into; every generated cycle's `targetRaceID` is set to
    ///     `race.id` (macro and meso levels only, per ``TrainingCycle/targetRaceID``).
    ///   - macro: The ordered phase/length structure to fill backward from the race.
    ///   - meso: The default build/recovery pattern; see
    ///     ``microcycles(from:to:macro:meso:athlete:)``.
    ///   - athlete: Supplies the timezone used for all day-granular boundaries.
    /// - Returns: One macro-level ``TrainingCycle``, the meso-level cycles of each surviving
    ///   ``MacroTemplate/MesoBlock`` (see the type's documentation on splitting), and one
    ///   micro-level cycle per surviving ``Microcycle`` —
    ///   parented micro → meso → macro. Empty under the same conditions as
    ///   ``microcycles(from:to:macro:meso:athlete:)``.
    public func layout(
        from start: Date,
        to race: Race,
        macro: MacroTemplate,
        meso: MesocycleTemplate,
        athlete: AthleteProfile
    ) -> [TrainingCycle] {
        let micros = microcycles(from: start, to: race, macro: macro, meso: meso, athlete: athlete)
        guard !micros.isEmpty else { return [] }

        return cycles(from: micros, macro: macro, race: race)
    }

    /// Generates the micros implied by `macro`, working backward from `raceDay` until `startDay` is
    /// reached, then returns them in chronological order. Each block uses its own
    /// ``MacroTemplate/MesoBlock/pattern`` when set, falling back to `meso` otherwise — so a single
    /// layout can mix patterns. The oldest micro may start before `startDay`.
    private func microSlots(macro: MacroTemplate, meso: MesocycleTemplate, startDay: Date, raceDay: Date, calendar: Calendar) -> [Microcycle] {
        var slots: [Microcycle] = []
        var cursorEnd = raceDay

        for blockIndex in macro.mesoBlocks.indices.reversed() {
            let block = macro.mesoBlocks[blockIndex]
            guard block.microCount > 0 else { continue }
            let pattern = block.pattern ?? meso

            // Newest first. Only the micros reaching `startDay` exist, and the meso split counts those.
            var ranges: [ClosedRange<Date>] = []
            while ranges.count < block.microCount, cursorEnd >= startDay {
                let lowerBound = calendar.date(byAdding: .day, value: -(pattern.microLengthDays - 1), to: cursorEnd)!
                ranges.append(lowerBound...cursorEnd)
                cursorEnd = calendar.date(byAdding: .day, value: -pattern.microLengthDays, to: cursorEnd)!
            }
            guard !ranges.isEmpty else { break }

            let roles = roles(for: block, pattern: pattern, microCount: ranges.count)
            for (range, role) in zip(ranges, roles.reversed()) {
                // The newest micro of all holds race day.
                slots.append(Microcycle(
                    dateRange: range, phase: block.phase, loadRole: slots.isEmpty ? .taper : role.loadRole,
                    mesoBlockIndex: blockIndex, mesoIndex: role.mesoIndex
                ))
            }
        }

        return slots.reversed()
    }

    /// The load role and meso (counted from the block's start) of each of the `microCount` newest
    /// micros of `block`, oldest first.
    private func roles(for block: MacroTemplate.MesoBlock, pattern: MesocycleTemplate, microCount: Int) -> [(loadRole: MicroLoadRole, mesoIndex: Int)] {
        // Positions are counted from the block's full length, so trimming drops the oldest ones.
        let positions = (block.microCount - microCount)..<block.microCount
        if block.phase == .taper || block.phase == .race {
            return positions.map { _ in (.taper, 0) }
        }
        let cycle = pattern.microRoles
        guard cycle.count > 1, cycle.last == .recovery else {
            return positions.map { (cycle.isEmpty ? .build : cycle[$0 % cycle.count], 0) }
        }
        return mesoLengths(microCount: microCount, patternLength: cycle.count).enumerated().flatMap { mesoIndex, length in
            var roles = Array(cycle.suffix(length))
            // A meso must load before it recovers; this is what makes a one-micro meso a build micro.
            if roles.allSatisfy({ $0 == .recovery }) { roles[0] = .build }
            return roles.map { ($0, mesoIndex) }
        }
    }

    /// The lengths of the fewest meso-cycles of at most `patternLength` micros that hold
    /// `microCount` micros: as equal as possible, longer ones first, except that when one of them is
    /// a single micro the shortest go first, so the last meso can end in recovery.
    private func mesoLengths(microCount: Int, patternLength: Int) -> [Int] {
        let count = (microCount + patternLength - 1) / patternLength
        let lengths = (0..<count).map { microCount / count + ($0 < microCount % count ? 1 : 0) }
        return lengths.last == 1 ? lengths.reversed() : lengths
    }

    /// Clamps the micro that straddles `startDay` — the "trim the oldest block" behavior described
    /// in the type's documentation. Micros entirely before `startDay` are never generated.
    private func trimmed(micros: [Microcycle], toStartOn startDay: Date) -> [Microcycle] {
        micros.map { slot in
            guard slot.dateRange.lowerBound < startDay else { return slot }
            return slot.replacing(dateRange: startDay...slot.dateRange.upperBound)
        }
    }

    /// Builds the macro/meso/micro `TrainingCycle` hierarchy from the surviving, chronologically
    /// ordered micro-cycles.
    func cycles(from micros: [Microcycle], macro: MacroTemplate, race: Race) -> [TrainingCycle] {
        let macroID = UUID()
        var result: [TrainingCycle] = []
        var weekNumber = 0

        var groupStart = 0
        var groupIndex = 0
        while groupStart < micros.count {
            let blockIndex = micros[groupStart].mesoBlockIndex
            let mesoIndex = micros[groupStart].mesoIndex
            var groupEnd = groupStart
            while groupEnd + 1 < micros.count, micros[groupEnd + 1].mesoBlockIndex == blockIndex, micros[groupEnd + 1].mesoIndex == mesoIndex {
                groupEnd += 1
            }
            let group = micros[groupStart...groupEnd]
            groupIndex += 1

            let mesoID = UUID()
            let mesoName = "\(macro.name) Meso \(groupIndex)"
            result.append(
                TrainingCycle(
                    id: mesoID,
                    level: .meso,
                    phase: macro.mesoBlocks[blockIndex].phase,
                    name: mesoName,
                    dateRange: group.first!.dateRange.lowerBound...group.last!.dateRange.upperBound,
                    parentID: macroID,
                    targetRaceID: race.id
                )
            )

            for micro in group {
                weekNumber += 1
                result.append(
                    TrainingCycle(
                        level: .micro,
                        phase: micro.phase,
                        loadRole: micro.loadRole,
                        name: "\(macro.name) Week \(weekNumber)",
                        dateRange: micro.dateRange,
                        parentID: mesoID
                    )
                )
            }

            groupStart = groupEnd + 1
        }

        let macroCycle = TrainingCycle(
            id: macroID,
            level: .macro,
            phase: macro.mesoBlocks[micros.first!.mesoBlockIndex].phase,
            name: macro.name,
            dateRange: micros.first!.dateRange.lowerBound...micros.last!.dateRange.upperBound,
            targetRaceID: race.id
        )
        result.insert(macroCycle, at: 0)

        return result
    }
}
