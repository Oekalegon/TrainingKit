import Foundation

/// A planned workout's test segment and where it lies on the workout's course (TRN-67).
public struct TestSegmentMatch: Sendable, Hashable {
    /// The segment: a ``Course`` of its own.
    public var segmentID: UUID
    /// Where on the workout's course it is run, in meters from that course's start, or `nil` when the course doesn't
    /// contain it (the athlete should choose or cut another).
    public var range: ClosedRange<Double>?
}
