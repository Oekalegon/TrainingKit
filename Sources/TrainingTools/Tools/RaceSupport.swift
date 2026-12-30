import Foundation
import TrainingCore

/// What a race tool refuses, in words the model can act on.
struct RaceRefused: Error, LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }

    init(_ message: String) { self.message = message }
}

/// A race's priority as tools take it.
public enum ToolRacePriority: String, Codable, ToolEnumSchema {
    case primary, secondary, tertiary

    var priority: RacePriority {
        switch self {
        case .primary: .primary
        case .secondary: .secondary
        case .tertiary: .tertiary
        }
    }
}

/// The race-day target the race tools take (KIT-26): exactly one kind, a pace, a heart rate or a perceived effort.
public struct ToolRaceTargetInput: Codable, Sendable, Equatable {
    /// The goal pace in seconds per kilometer.
    public var paceSecondsPerKm: Double?
    /// The lower end of the heart-rate range, in beats per minute. Alone it is the single value aimed at.
    public var heartRateLowBPM: Double?
    /// The upper end of the heart-rate range.
    public var heartRateHighBPM: Double?
    /// Perceived effort, 1 to 10.
    public var effort: Int?

    public init(paceSecondsPerKm: Double? = nil, heartRateLowBPM: Double? = nil, heartRateHighBPM: Double? = nil, effort: Int? = nil) {
        self.paceSecondsPerKm = paceSecondsPerKm
        self.heartRateLowBPM = heartRateLowBPM
        self.heartRateHighBPM = heartRateHighBPM
        self.effort = effort
    }

    /// The kit's target, checked for sense.
    func target() throws -> SpecificPhaseTarget {
        let hasHeartRate = heartRateLowBPM != nil || heartRateHighBPM != nil
        guard [paceSecondsPerKm != nil, hasHeartRate, effort != nil].filter({ $0 }).count == 1 else {
            throw RaceRefused("A target takes one of paceSecondsPerKm, heartRateLowBPM (with heartRateHighBPM for a range) or effort.")
        }
        if let pace = paceSecondsPerKm {
            guard pace.isFinite, (60...3_600).contains(pace) else {
                throw RaceRefused("paceSecondsPerKm is in seconds per kilometer, 60 to 3600.")
            }
            return .pace(secondsPerKilometer: pace)
        }
        if let effort {
            guard SpecificPhaseTarget.perceivedEffortRange.contains(effort) else { throw RaceRefused("effort is 1 to 10.") }
            return .perceivedEffort(effort)
        }
        guard let low = heartRateLowBPM, (30...250).contains(low), (low...250).contains(heartRateHighBPM ?? low) else {
            throw RaceRefused("A heart rate needs heartRateLowBPM, 30 to 250, and a heartRateHighBPM no lower than it.")
        }
        return .heartRate(beatsPerMinute: low...(heartRateHighBPM ?? low))
    }
}

/// A race's target as tools show it (KIT-26): the fields of ``ToolRaceTargetInput``, or a pace still to be predicted.
public struct ToolRaceTarget: Codable, Sendable, Equatable {
    /// The goal pace in seconds per kilometer.
    public var paceSecondsPerKm: Double?
    /// The lower end of the heart-rate range, in beats per minute. Alone it is the single value aimed at.
    public var heartRateLowBPM: Double?
    /// The upper end of the heart-rate range.
    public var heartRateHighBPM: Double?
    /// Perceived effort, 1 to 10.
    public var effort: Int?
    /// The athlete wants a pace worked out from fitness. The tools can't set it.
    public var predictedFromFitness: Bool?

    public init(
        paceSecondsPerKm: Double? = nil, heartRateLowBPM: Double? = nil, heartRateHighBPM: Double? = nil, effort: Int? = nil,
        predictedFromFitness: Bool? = nil
    ) {
        self.paceSecondsPerKm = paceSecondsPerKm
        self.heartRateLowBPM = heartRateLowBPM
        self.heartRateHighBPM = heartRateHighBPM
        self.effort = effort
        self.predictedFromFitness = predictedFromFitness
    }

    init(_ target: SpecificPhaseTarget) {
        self.init()
        switch target {
        case .pace(let seconds): paceSecondsPerKm = seconds
        case .heartRate(let range):
            heartRateLowBPM = range.lowerBound
            heartRateHighBPM = range.upperBound
        case .perceivedEffort(let rating): effort = rating
        case .predictedFromFitness: predictedFromFitness = true
        }
    }
}

/// What the race tools share: how a race is shown, and what they accept.
enum RaceSupport {
    /// Race writes run one at a time: each reads the store before it saves, and there is no delete tool to undo a twin.
    static let writes = SerialWrites()
    /// The most meters a race can be.
    static let maximumDistanceMeters = 1_000_000.0
    /// How many days ahead a race can be set.
    static let maximumDaysAhead = 1_830

    /// The course names by id, or `nil` when the host keeps no courses.
    static func courseNames(_ context: ToolContext) async throws -> [UUID: String]? {
        guard let store = context.stores.courseStore else { return nil }
        return Dictionary(try await store.courseSummaries().map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    /// `race` as the tools show it. A course that no longer exists reads as none.
    static func item(_ race: Race, courseNames: [UUID: String]?, in zone: TimeZone) -> ListRacesTool.Item {
        var courseID = race.courseID
        var courseName: String?
        if let courseNames, let id = courseID {
            courseName = courseNames[id]
            if courseName == nil { courseID = nil }
        }
        return ListRacesTool.Item(
            id: race.id, name: race.name, date: ToolDay.string(race.date, in: zone), priority: ToolNames.snake(race.priority),
            distanceMeters: race.distanceMeters, expectedLoadOverride: race.expectedLoadOverride, courseID: courseID,
            courseName: courseName, target: race.specificPhaseTarget.map(ToolRaceTarget.init),
            isTrail: race.isTrail)
    }

    static func day(_ text: String, _ context: ToolContext) throws -> Date {
        let day = try ToolDay.start(of: text, in: context.athlete.timeZone)
        let limit = context.today.addingTimeInterval(Double(maximumDaysAhead) * 86_400)
        guard day <= limit, text >= "1970" else { throw RaceRefused("\(text) is not a likely race day. Check the year.") }
        return day
    }

    static func distance(_ meters: Double) throws -> Double {
        guard meters.isFinite, meters > 0, meters <= maximumDistanceMeters else {
            throw RaceRefused("distanceMeters must be above 0 and at most 1000000 (1000 km). It is in meters.")
        }
        return meters
    }

    static func load(_ load: Double) throws -> Double {
        guard load.isFinite, load >= 0, load <= 10_000 else {
            throw RaceRefused("expectedLoadOverride must be a TRIMP load between 0 and 10000.")
        }
        return load
    }

    /// Refuses `race` when another race on its day has its name, ignoring case and surrounding spaces.
    static func refuseTwin(of race: Race, _ context: ToolContext) async throws {
        let zone = context.athlete.timeZone
        let day = ToolDay.string(race.date, in: zone)
        let sameDay = try await context.stores.raceStore.races(in: ToolDay.range(from: day, to: day, in: zone))
        func plain(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let twin = sameDay.first(where: { $0.id != race.id && plain($0.name).localizedCaseInsensitiveCompare(plain(race.name)) == .orderedSame }) {
            throw RaceRefused("'\(twin.name)' is already on \(day), with id \(twin.id.uuidString). Use update_race on it.")
        }
    }

    static func course(_ id: UUID, _ context: ToolContext) async throws -> UUID {
        guard let store = context.stores.courseStore, try await store.course(id: id) != nil else {
            throw RaceRefused("There is no course \(id.uuidString). Use list_courses.")
        }
        return id
    }

    /// Saves `race` to the store, and gives it to the draft so that its findings count it.
    static func save(_ race: Race, _ context: ToolContext) async throws -> ListRacesTool.Item {
        try race.validate()
        // Read first: once the race is saved, the call must not fail.
        let names = try await courseNames(context)
        try await context.stores.raceStore.upsert([race])
        await context.sandbox.noteRace(race)
        return item(race, courseNames: names, in: context.athlete.timeZone)
    }
}

/// Runs pieces of work one after another, also across their suspensions, which an actor alone doesn't.
actor SerialWrites {
    private var last: Task<Void, Never>?

    func run<Value: Sendable>(_ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let previous = last
        let task = Task {
            await previous?.value
            return try await work()
        }
        last = Task { _ = await task.result }
        return try await task.value
    }
}
