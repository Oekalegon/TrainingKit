import Foundation
import TrainingCore

/// What `add_race` and `update_race` return.
public struct RaceToolOutput: Codable, Sendable, Equatable {
    /// The race as saved.
    public var race: ListRacesTool.Item
}

/// `add_race`: adds a race (KIT-26). It is saved at once, not drafted.
public struct AddRaceTool: TrainingTool {
    /// The race.
    public struct Input: ToolInput {
        public var name: String
        /// The race day, `yyyy-MM-dd`, in the athlete's time zone.
        public var date: String
        public var priority: ToolRacePriority
        public var distanceMeters: Double
        /// An id from `list_courses`.
        public var courseID: UUID?
        public var target: ToolRaceTargetInput?
        /// The load the race adds on its day, in TRIMP units; estimated when left out.
        public var expectedLoadOverride: Double?
        /// Whether it is a trail or mountain race; a road race when left out.
        public var isTrail: Bool?

        public init(
            name: String, date: String, priority: ToolRacePriority, distanceMeters: Double, courseID: UUID? = nil,
            target: ToolRaceTargetInput? = nil, expectedLoadOverride: Double? = nil, isTrail: Bool? = nil
        ) {
            self.name = name
            self.date = date
            self.priority = priority
            self.distanceMeters = distanceMeters
            self.courseID = courseID
            self.target = target
            self.expectedLoadOverride = expectedLoadOverride
            self.isTrail = isTrail
        }

        public static let example = Input(
            name: "City Marathon", date: "2027-04-11", priority: .primary, distanceMeters: 42_195, courseID: UUID(),
            target: ToolRaceTargetInput(paceSecondsPerKm: 270, heartRateLowBPM: 150, heartRateHighBPM: 160, effort: 8),
            expectedLoadOverride: 300, isTrail: false)
    }

    public typealias Output = RaceToolOutput

    public static let name = "add_race"
    public static let description = """
        Adds a race to the athlete's calendar. It is saved at once, not drafted, and there is no tool to delete it, so add only \
        what the athlete asked for and check list_races first. distanceMeters is in meters. courseID comes from list_courses. \
        target is optional and takes one of paceSecondsPerKm, heartRateLowBPM with heartRateHighBPM, or effort (1 to 10). \
        expectedLoadOverride (TRIMP) only when the athlete gives one. isTrail is true for a trail or mountain race.
        """
    public static let isMutating = true

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let name = try DraftSupport.checkName(input.name)
        let date = try RaceSupport.day(input.date, context)
        let distance = try RaceSupport.distance(input.distanceMeters)
        let load = try input.expectedLoadOverride.map(RaceSupport.load)
        let target = try input.target?.target()
        var courseID: UUID?
        if let id = input.courseID { courseID = try await RaceSupport.course(id, context) }

        let race = Race(
            name: name, date: date, priority: input.priority.priority, distanceMeters: distance, specificPhaseTarget: target,
            expectedLoadOverride: load, courseID: courseID, isTrail: input.isTrail ?? false)
        // There is no delete tool, so a repeated call must not leave a second copy.
        return try await RaceSupport.writes.run {
            try await RaceSupport.refuseTwin(of: race, context)
            return Output(race: try await RaceSupport.save(race, context))
        }
    }
}

/// `update_race`: changes the fields given of a race, and can clear its course, target and load (KIT-26). It is saved
/// at once, not drafted.
public struct UpdateRaceTool: TrainingTool {
    /// What can be cleared.
    public enum Field: String, Codable, ToolEnumSchema {
        case course, target, expectedLoadOverride
    }

    /// The change.
    public struct Input: ToolInput {
        /// An id from `list_races`.
        public var id: UUID
        public var name: String?
        /// The race day, `yyyy-MM-dd`, in the athlete's time zone.
        public var date: String?
        public var priority: ToolRacePriority?
        public var distanceMeters: Double?
        public var courseID: UUID?
        public var target: ToolRaceTargetInput?
        public var expectedLoadOverride: Double?
        /// Whether it is a trail or mountain race.
        public var isTrail: Bool?
        /// What to remove from the race.
        public var clear: [Field]?

        public init(
            id: UUID, name: String? = nil, date: String? = nil, priority: ToolRacePriority? = nil, distanceMeters: Double? = nil,
            courseID: UUID? = nil, target: ToolRaceTargetInput? = nil, expectedLoadOverride: Double? = nil, clear: [Field]? = nil,
            isTrail: Bool? = nil
        ) {
            self.id = id
            self.name = name
            self.date = date
            self.priority = priority
            self.distanceMeters = distanceMeters
            self.courseID = courseID
            self.target = target
            self.expectedLoadOverride = expectedLoadOverride
            self.clear = clear
            self.isTrail = isTrail
        }

        public static let example = Input(
            id: UUID(), name: "City Marathon", date: "2027-04-11", priority: .secondary, distanceMeters: 42_195, courseID: UUID(),
            target: AddRaceTool.Input.example.target, expectedLoadOverride: 300, clear: [.course], isTrail: true)
    }

    public typealias Output = RaceToolOutput

    public static let name = "update_race"
    public static let description = """
        Changes a race: only the fields given; the rest stay. clear removes the course, target or expectedLoadOverride. The \
        change is saved at once, not drafted. distanceMeters is in meters. target replaces the old one and takes one of \
        paceSecondsPerKm, heartRateLowBPM with heartRateHighBPM, or effort (1 to 10). A race can't be deleted.
        """
    public static let isMutating = true

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let cleared = Set(input.clear ?? [])
        guard !(cleared.contains(.course) && input.courseID != nil), !(cleared.contains(.target) && input.target != nil),
            !(cleared.contains(.expectedLoadOverride) && input.expectedLoadOverride != nil)
        else { throw RaceRefused("A field can't be both set and cleared.") }
        guard !cleared.isEmpty || input.name != nil || input.date != nil || input.priority != nil || input.distanceMeters != nil
            || input.courseID != nil || input.target != nil || input.expectedLoadOverride != nil
            || input.isTrail != nil
        else { throw RaceRefused("Give at least one field to change or clear.") }
        return try await RaceSupport.writes.run { try await Self.apply(input, clearing: cleared, context) }
    }

    private static func apply(_ input: Input, clearing cleared: Set<Field>, _ context: ToolContext) async throws -> Output {
        guard var race = try await context.stores.raceStore.race(id: input.id) else {
            throw RaceRefused("There is no race \(input.id.uuidString). Use list_races.")
        }

        if let name = input.name { race.name = try DraftSupport.checkName(name) }
        if let date = input.date { race.date = try RaceSupport.day(date, context) }
        if let priority = input.priority { race.priority = priority.priority }
        if let meters = input.distanceMeters { race.distanceMeters = try RaceSupport.distance(meters) }
        if let id = input.courseID { race.courseID = try await RaceSupport.course(id, context) }
        if let target = input.target { race.specificPhaseTarget = try target.target() }
        if let load = input.expectedLoadOverride { race.expectedLoadOverride = try RaceSupport.load(load) }
        if let isTrail = input.isTrail { race.isTrail = isTrail }
        if cleared.contains(.course) { race.courseID = nil }
        if cleared.contains(.target) { race.specificPhaseTarget = nil }
        if cleared.contains(.expectedLoadOverride) { race.expectedLoadOverride = nil }
        // Only when it moves or is renamed: a pair that already exists can still be changed.
        if input.name != nil || input.date != nil { try await RaceSupport.refuseTwin(of: race, context) }
        return Output(race: try await RaceSupport.save(race, context))
    }
}
