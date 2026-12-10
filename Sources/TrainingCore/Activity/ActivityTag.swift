import Foundation

/// A label on an activity (IOS-120): one of the built-in tags, or one of the athlete's own.
///
/// Encoded as its name. Two tags are the same when their names differ in case only, and a name that spells a
/// built-in tag is that tag.
public struct ActivityTag: Sendable, Hashable, Codable {
    /// A built-in tag's fixed identifier, or the athlete's own words.
    public let name: String

    /// A race.
    public static let race = ActivityTag(builtIn: "race")
    /// The long run of the week.
    public static let longRun = ActivityTag(builtIn: "longRun")
    /// A planned workout other than a long run, a race or a recovery.
    public static let workout = ActivityTag(builtIn: "workout")
    /// A very easy run to recover.
    public static let recovery = ActivityTag(builtIn: "recovery")

    /// The built-in tags, in the order they are offered.
    public static let builtIn: [ActivityTag] = [.race, .longRun, .workout, .recovery]

    /// Whether this is one of ``builtIn``.
    public var isBuiltIn: Bool { Self.builtIn.contains(self) }

    private init(builtIn name: String) {
        self.name = name
    }

    /// Creates a tag from what the athlete typed, trimmed; `nil` when nothing is left.
    ///
    /// - Parameter text: The tag's name. "Long run", "long run" and "longRun" are all ``longRun``.
    public init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let key = Self.key(trimmed)
        name = ["race", "longRun", "workout", "recovery"].first { Self.key($0) == key } ?? trimmed
    }

    /// The tag a planned workout of this type puts on the activity linked to it: ``workout`` for every planned
    /// workout, except that a long run, a race and a recovery have their own tag.
    ///
    /// - Parameter sessionType: The workout's session type, `nil` for a workout without one.
    public init(sessionType: SessionType?) {
        switch sessionType {
        case .long: self = .longRun
        case .race: self = .race
        case .recovery: self = .recovery
        case .easy, .interval, .tempo, .hillRepeats, nil: self = .workout
        }
    }

    /// `tags` without repeats, the built-in ones first in their own order, then the others as given.
    public static func normalized(_ tags: [ActivityTag]) -> [ActivityTag] {
        var seen: Set<ActivityTag> = []
        let own = tags.filter { !$0.isBuiltIn && seen.insert($0).inserted }
        return builtIn.filter(tags.contains) + own
    }

    private static func key(_ name: String) -> String {
        name.lowercased().filter { !$0.isWhitespace }
    }

    public static func == (lhs: ActivityTag, rhs: ActivityTag) -> Bool {
        lhs.name.lowercased() == rhs.name.lowercased()
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(name.lowercased())
    }

    public init(from decoder: Decoder) throws {
        name = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(name)
    }
}
