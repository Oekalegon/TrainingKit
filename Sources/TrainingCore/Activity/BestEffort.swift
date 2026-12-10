import Foundation

/// The fastest stretch of one distance within an ``Activity``; see ``BestEffortCalculator``.
public struct BestEffort: Sendable, Codable, Hashable {
    /// The distance covered, in meters. Stored as a number rather than a ``BestEffortDistance``, so
    /// data written by a version that knows more distances still decodes.
    public let distanceMeters: Double
    /// Seconds from ``Activity/start`` to the moment the effort began.
    public let startOffset: TimeInterval
    /// How long the effort took, in seconds of elapsed time, including any pause inside it.
    public let duration: TimeInterval

    /// The standard distance this effort is for, or `nil` if it isn't one this version knows.
    public var distance: BestEffortDistance? {
        BestEffortDistance.allCases.first { $0.meters == distanceMeters }
    }

    /// Creates a best effort.
    ///
    /// - Parameters:
    ///   - distanceMeters: The distance covered, in meters.
    ///   - startOffset: Seconds from the activity's start to the start of the effort.
    ///   - duration: Elapsed seconds the effort took.
    public init(distanceMeters: Double, startOffset: TimeInterval, duration: TimeInterval) {
        self.distanceMeters = distanceMeters
        self.startOffset = startOffset
        self.duration = duration
    }
}
