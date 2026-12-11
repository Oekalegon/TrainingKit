import Foundation

/// A run's form over time (IOS-129): how much the runner bounces, how long a foot is on the ground,
/// and how long a stride is.
///
/// Each series is empty when the source has none. Only the Apple Watch (Series 6 and later) records
/// them, and only for runs.
public struct RunningDynamicsSeries: Sendable, Codable, Hashable {
    /// Vertical oscillation in centimeters: how far the torso moves up and down.
    public var verticalOscillation: [RunningDynamicsSample]
    /// Ground contact time in milliseconds: how long each step keeps the foot on the ground.
    public var groundContactTime: [RunningDynamicsSample]
    /// Stride length in meters.
    public var strideLength: [RunningDynamicsSample]

    /// Whether none of the three series has a sample.
    public var isEmpty: Bool {
        verticalOscillation.isEmpty && groundContactTime.isEmpty && strideLength.isEmpty
    }

    /// Creates a series set.
    ///
    /// - Parameters:
    ///   - verticalOscillation: Vertical oscillation in centimeters.
    ///   - groundContactTime: Ground contact time in milliseconds.
    ///   - strideLength: Stride length in meters.
    public init(
        verticalOscillation: [RunningDynamicsSample] = [], groundContactTime: [RunningDynamicsSample] = [],
        strideLength: [RunningDynamicsSample] = []
    ) {
        self.verticalOscillation = verticalOscillation
        self.groundContactTime = groundContactTime
        self.strideLength = strideLength
    }

    /// The series of two pieces of one session, each in time order.
    static func joined(_ first: RunningDynamicsSeries, _ second: RunningDynamicsSeries) -> RunningDynamicsSeries {
        func merged(_ a: [RunningDynamicsSample], _ b: [RunningDynamicsSample]) -> [RunningDynamicsSample] {
            (a + b).sorted { $0.time < $1.time }
        }
        return RunningDynamicsSeries(
            verticalOscillation: merged(first.verticalOscillation, second.verticalOscillation),
            groundContactTime: merged(first.groundContactTime, second.groundContactTime),
            strideLength: merged(first.strideLength, second.strideLength)
        )
    }
}
