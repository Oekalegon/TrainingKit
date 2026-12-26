import Foundation
import TrainingCore

/// `layout_cycles`: lays out a new plan's macro, meso and micro cycles backwards from its race.
public struct LayoutCyclesTool: TrainingTool {
    /// The layout.
    public struct Input: ToolInput {
        /// A stretch of micro cycles with one emphasis.
        public struct Block: Codable, Sendable {
            /// For example `base`, `build`, `peak` or `taper`.
            public var phase: String
            /// The number of micro cycles: calendar weeks unless ``LayoutCyclesTool/Input/microDays`` says otherwise.
            public var weeks: Int
            /// Why the block is shaped as it is, kept on its first meso cycle.
            public var notes: String?

            public init(phase: String, weeks: Int, notes: String? = nil) {
                self.phase = phase
                self.weeks = weeks
                self.notes = notes
            }
        }

        /// The race the cycles build to, an id from `list_races`.
        public var raceID: UUID
        /// The blocks in order; the last ends on race day.
        public var blocks: [Block]
        /// The load pattern of the weeks: `3:1` (default), `2:1` or `linear`.
        public var pattern: String?
        /// The first day the layout may begin, `yyyy-MM-dd`; today when left out.
        public var from: String?
        /// The length of a micro cycle in days: 7 (default), 10 or 14.
        public var microDays: Int?
        /// Why the season is shaped as it is, kept on the macro cycle.
        public var notes: String?

        public init(
            raceID: UUID, blocks: [Block], pattern: String? = nil, from: String? = nil, microDays: Int? = nil,
            notes: String? = nil
        ) {
            self.raceID = raceID
            self.blocks = blocks
            self.pattern = pattern
            self.from = from
            self.microDays = microDays
            self.notes = notes
        }

        public static let example = Input(
            raceID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            blocks: [
                Block(phase: "base", weeks: 8, notes: "Build aerobic volume before any speed."),
                Block(phase: "taper", weeks: 2),
            ],
            pattern: "3:1", from: "2027-01-04", microDays: 7, notes: "One peak, for the spring marathon.")
    }

    /// One cycle of the layout.
    public struct Item: Codable, Sendable, Equatable {
        /// The draft's id, for `set_notes`; approving a new plan gives its cycles new ones.
        public var id: UUID
        public var level: String
        public var phase: String
        public var loadRole: String?
        public var name: String
        public var from: String
        public var to: String
        public var notes: String?

        init(_ cycle: TrainingCycle, in zone: TimeZone) {
            id = cycle.id
            level = ToolNames.snake(cycle.level)
            phase = cycle.phase.id
            loadRole = cycle.loadRole.map { ToolNames.snake($0) }
            name = cycle.name
            from = ToolDay.string(cycle.dateRange.lowerBound, in: zone)
            to = ToolDay.string(cycle.dateRange.upperBound, in: zone)
            notes = cycle.notes
        }

        /// `cycles` as items, the first to start first.
        static func list(_ cycles: [TrainingCycle], in zone: TimeZone) -> [Item] {
            cycles.sorted {
                ($0.dateRange.lowerBound, ToolNames.snake($0.level), $0.id.uuidString)
                    < ($1.dateRange.lowerBound, ToolNames.snake($1.level), $1.id.uuidString)
            }
            .map { Item($0, in: zone) }
        }
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        public var cycles: [Item]
        public var assessment: DraftSupport.Assessment
    }

    public static let name = "layout_cycles"
    public static let description = """
        Lays out macro, meso and micro cycles in a new plan's draft, backwards from a race, replacing the draft's cycles and \
        making that race the plan's target. Call start_draft_plan first. blocks are in time order, the last one ending on race \
        day, each a phase (such as base, build, peak or taper) and its weeks. pattern is the load pattern of the micro \
        cycles: 3:1 (default), 2:1 or linear. microDays is the length of a micro cycle in days: 7 (default), 10 or 14; with \
        10 or 14, a block's weeks counts micro cycles of that length. from is the first day it may begin, today when left out. \
        The cycles are named after the plan. Say why it is shaped this way: notes for the whole season and on each block (kept \
        on the block's first meso cycle), a sentence or two on focus, load and how it serves the goal. Use set_notes for a \
        single week or meso. Returns the cycles with their ids and dates, so place workouts to match.
        """
    public static let isMutating = true

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let notNewPlan = DraftRefused("Cycles are laid out in a new plan's draft only. Call start_draft_plan first.")
        guard let planName = await context.sandbox.newPlan?.name else { throw notNewPlan }
        var pattern: MesocycleTemplate
        switch input.pattern ?? "3:1" {
        case "3:1": pattern = .threeToOne
        case "2:1": pattern = .twoToOne
        case "linear": pattern = .linear
        default: throw DraftRefused("pattern is 3:1, 2:1 or linear.")
        }
        let microDays = input.microDays ?? pattern.microLengthDays
        guard [7, 10, 14].contains(microDays) else { throw DraftRefused("microDays is 7, 10 or 14.") }
        pattern.microLengthDays = microDays
        guard (1...12).contains(input.blocks.count), input.blocks.allSatisfy({ (1...52).contains($0.weeks) }) else {
            throw DraftRefused("Give 1 to 12 blocks, each with weeks from 1 to 52 micro cycles.")
        }
        let seasonNotes = try input.notes.map { try DraftSupport.checkNotes($0) } ?? nil
        let blockNotes = try input.blocks.map { block in try block.notes.map { try DraftSupport.checkNotes($0) } ?? nil }
        let macro = MacroTemplate(
            name: planName,
            mesoBlocks: try input.blocks.map {
                .init(phase: CyclePhase(try DraftSupport.checkName($0.phase)), microCount: $0.weeks)
            })
        let zone = context.athlete.timeZone
        let start = try input.from.map { try DraftSupport.upcomingDay($0, context) }
            ?? DraftSupport.start(of: context.today, context)
        let races = try await context.stores.raceStore.races(in: start...start.addingTimeInterval(3 * 365 * 86_400))
        guard let race = races.first(where: { $0.id == input.raceID }) else {
            throw DraftRefused("There is no upcoming race \(input.raceID.uuidString). Use list_races.")
        }
        let builder = CycleLayoutBuilder()
        var cycles = builder.layout(from: start, to: race, macro: macro, meso: pattern, athlete: context.athlete)
        guard !cycles.isEmpty else { throw DraftRefused("No cycles fit between the start and the race.") }
        // The micro cycles say which block they came from, and a block's first one starts its first meso.
        let micros = builder.microcycles(from: start, to: race, macro: macro, meso: pattern, athlete: context.athlete)
        for (block, notes) in blockNotes.enumerated() where notes != nil {
            guard let first = micros.first(where: { $0.mesoBlockIndex == block })?.dateRange.lowerBound,
                let meso = cycles.firstIndex(where: { $0.level == .meso && $0.dateRange.lowerBound == first })
            else { continue }
            cycles[meso].notes = notes
        }
        if let index = cycles.firstIndex(where: { $0.level == .macro }) { cycles[index].notes = seasonNotes }
        // Checked again inside: a reset may have come in while the races were read.
        guard try await context.sandbox.layOut(cycles, targetRaceID: race.id, today: context.today) else { throw notNewPlan }
        return Output(
            cycles: Item.list(cycles, in: zone),
            assessment: await DraftSupport.assessment(context))
    }
}
