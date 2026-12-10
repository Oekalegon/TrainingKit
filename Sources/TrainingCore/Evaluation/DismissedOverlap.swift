import Foundation

/// An overlap warning the athlete dismissed (IOS-121): the pair of activities it was about, in either order.
///
/// An activity is named by what a re-import keeps, its HealthKit workout or file, as its ``Activity/id`` may not
/// survive one. An activity entered by hand has only its id.
public struct DismissedOverlap: Sendable, Codable, Hashable {
    /// Thrown by an ``ActivityStore`` that has nowhere to keep a dismissal.
    public struct UnsupportedStore: Error {
        /// The error.
        public init() {}
    }

    /// The lower of the two activities' keys.
    public let first: String
    /// The higher of the two activities' keys.
    public let second: String

    /// The dismissal of the warning about these two activities.
    public init(_ a: Activity, _ b: Activity) {
        self.init(keys: Self.key(a), Self.key(b))
    }

    /// A dismissal from the keys of a stored one.
    public init(keys a: String, _ b: String) {
        first = min(a, b)
        second = max(a, b)
    }

    private static func key(_ activity: Activity) -> String {
        switch activity.source {
        case .healthKit(let workoutID): "healthKit:\(workoutID.uuidString)"
        // Normalized as the store's source key is, so two spellings of one file are one activity.
        case .fitFile(let url): "fitFile:\(url.resolvingSymlinksInPath().absoluteString)"
        case .manual, .testing: "activity:\(activity.id.uuidString)"
        }
    }
}
