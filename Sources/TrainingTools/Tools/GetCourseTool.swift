import Foundation
import TrainingCore

/// `get_course`: one course's length and elevation, and how a test segment fits on it (KIT-42).
///
/// Only distances and heights leave: never the line, which says where the athlete will be.
public struct GetCourseTool: TrainingTool {
    /// The course, and optionally a segment to fit on it.
    public struct Input: ToolInput {
        /// An id from `list_courses`.
        public var courseID: UUID
        /// A course to look for on it.
        public var testSegmentID: UUID?

        public init(courseID: UUID, testSegmentID: UUID? = nil) {
            self.courseID = courseID
            self.testSegmentID = testSegmentID
        }

        public static let example = Input(
            courseID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            testSegmentID: UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
    }

    /// A height along the course.
    public struct Height: Codable, Sendable, Equatable {
        public var atMeters: Double
        public var altitudeMeters: Double
    }

    /// A stretch, in meters.
    public struct Stretch: Codable, Sendable, Equatable {
        public var fromMeters: Double
        public var toMeters: Double
    }

    /// How the segment fits.
    public struct Segment: Codable, Sendable, Equatable {
        public var name: String
        public var distanceMeters: Double
        /// Whether the course follows all of it, in its direction, within 30 m.
        public var isOnCourse: Bool
        /// Where on the course it is run.
        public var onCourse: Stretch?
        /// Where along the segment the course is more than 30 m from it. Empty while `isOnCourse` is false means the
        /// course runs it the other way, or not in one go.
        public var missed: [Stretch]
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        public var id: UUID
        public var name: String
        public var distanceMeters: Double
        /// `nil` for a course without heights.
        public var ascentMeters: Double?
        public var descentMeters: Double?
        /// At most 51 heights, evenly spaced.
        public var profile: [Height]
        public var testSegment: Segment?
    }

    public static let name = "get_course"
    public static let description = """
        One course: its length, climb and descent and a height profile, never its position. Give testSegmentID (another \
        course) to see whether this one contains it, where it is run, or which stretches of it are missed.
        """
    public static let isMutating = false

    /// The intervals of the profile.
    static let profileIntervals = 50

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let course = try await ToolCourses.course(input.courseID, context)
        var segment: Segment?
        if let id = input.testSegmentID {
            let wanted = try await ToolCourses.course(id, context)
            let range = course.range(of: wanted.points)
            segment = Segment(
                name: wanted.name, distanceMeters: wanted.distanceMeters.rounded(), isOnCourse: range != nil,
                onCourse: range.map { Stretch(fromMeters: $0.lowerBound.rounded(), toMeters: $0.upperBound.rounded()) },
                missed: range != nil ? [] : course.missedStretches(of: wanted.points).map {
                    Stretch(fromMeters: $0.lowerBound.rounded(), toMeters: $0.upperBound.rounded())
                })
        }
        let length = course.distanceMeters
        var stats: ElevationStats?
        var profile: [Height] = []
        if course.hasElevation, length > 0 {
            let valid = course.points.filter(\.hasValidCoordinate)
            // One sample a second, whatever the distance between points, keeps the course in one piece.
            let origin = Date(timeIntervalSinceReferenceDate: 0)
            stats = ElevationStats(samples: valid.enumerated().compactMap { index, point in
                point.altitude.map { ElevationSample(time: origin.addingTimeInterval(TimeInterval(index)), meters: $0) }
            })
            var along = 0.0, index = 0
            for step in 0...Self.profileIntervals {
                let target = length * Double(step) / Double(Self.profileIntervals)
                while index + 1 < valid.count, along + valid[index].distance(to: valid[index + 1]) <= target {
                    along += valid[index].distance(to: valid[index + 1])
                    index += 1
                }
                if let altitude = valid[index].altitude {
                    profile.append(Height(atMeters: target.rounded(), altitudeMeters: altitude.rounded()))
                }
            }
        }
        return Output(
            id: course.id, name: course.name, distanceMeters: length.rounded(), ascentMeters: stats?.gainMeters.rounded(),
            descentMeters: stats?.lossMeters.rounded(), profile: profile, testSegment: segment)
    }
}
