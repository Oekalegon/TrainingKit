import Foundation

/// A distance a ``BestEffort`` is looked for over.
public enum BestEffortDistance: CaseIterable, Sendable, Hashable {
    case meters400
    case meters800
    case kilometer1
    case mile1
    case kilometers5
    case kilometers10
    case halfMarathon
    case marathon

    /// The distance in meters.
    public var meters: Double {
        switch self {
        case .meters400: 400
        case .meters800: 800
        case .kilometer1: 1000
        case .mile1: 1609.344
        case .kilometers5: 5000
        case .kilometers10: 10_000
        case .halfMarathon: 21_097.5
        case .marathon: 42_195
        }
    }
}
