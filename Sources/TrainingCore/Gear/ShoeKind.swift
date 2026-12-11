/// The kind of workout a pair of shoes can be the default for (IOS-145), told apart by venue.
public enum ShoeKind: String, Sendable, Codable, Hashable, CaseIterable {
    case road, track, trail
    /// On a treadmill or elsewhere indoors.
    case indoor

    /// The sports that are done in shoes and get a default pair.
    public static let sports: Set<Sport> = [.running, .walking, .hiking]

    /// The kind of an activity of `sport` at `venue`, or `nil` for a sport without shoes. An unspecified venue
    /// counts as road.
    ///
    /// - Parameters:
    ///   - sport: The activity's sport.
    ///   - venue: Where it took place, if known.
    public init?(sport: Sport, venue: Venue?) {
        guard Self.sports.contains(sport) else { return nil }
        switch venue {
        case .indoor(.track)?, .outdoor(.track)?: self = .track
        case .indoor?: self = .indoor
        case .outdoor(.trail)?, .outdoor(.offtrail)?: self = .trail
        case .outdoor(.road)?, .outdoor(nil)?, nil: self = .road
        }
    }
}
