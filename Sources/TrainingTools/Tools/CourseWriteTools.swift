import Foundation
import TrainingCore

/// A course as the write tools return it.
public struct CourseToolOutput: Codable, Sendable, Equatable {
    public var id: UUID
    public var name: String
    public var distanceMeters: Double

    init(_ course: Course) {
        id = course.id
        name = course.name
        distanceMeters = course.distanceMeters.rounded()
    }
}

extension ToolCourses {
    static func model(_ context: ToolContext) throws -> TrainingModel {
        guard let model = context.courses else { throw DraftRefused("Courses can't be changed here.") }
        return model
    }

    /// Courses made by tools are made one at a time: each looks for a twin before it saves.
    static let writes = SerialWrites()

    /// Refuses a new course named like a stored one, ignoring case: there is no delete tool, so a repeated call must
    /// not leave a second copy.
    static func refuseTwin(named name: String, _ context: ToolContext) async throws {
        if let twin = try await names(context).first(where: { $0.value.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
            throw DraftRefused("There is already a course '\(twin.value)', with id \(twin.key.uuidString). Use it, or give another name.")
        }
    }

    /// Refuses a part that isn't a stretch of a line `length` meters long.
    static func checkPart(from start: Double?, to end: Double?, of length: Double) throws {
        let start = start ?? 0, end = end ?? length
        guard start.isFinite, end.isFinite, start >= 0, start < end, start < length else {
            // The track's length isn't known yet for a course still to be made.
            let known = length < .greatestFiniteMagnitude ? ", which is \(Int(length)) m long" : ""
            throw DraftRefused("startMeters and endMeters are meters along the line\(known).")
        }
    }
}

/// `rename_course`: saved at once.
public struct RenameCourseTool: TrainingTool {
    public struct Input: ToolInput {
        public var courseID: UUID
        public var name: String

        public init(courseID: UUID, name: String) {
            self.courseID = courseID
            self.name = name
        }

        public static let example = Input(courseID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, name: "Hill loop")
    }

    public typealias Output = CourseToolOutput

    public static let name = "rename_course"
    public static let description = "Renames a course. It is saved at once, not drafted."
    public static let isMutating = true

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let name = try DraftSupport.checkName(input.name)
        let model = try ToolCourses.model(context)
        var course = try await ToolCourses.course(input.courseID, context)
        course.name = name
        return Output(try await model.save(course))
    }
}

/// `cut_course`: a new course from part of another, also to shorten one or make a test segment.
public struct CutCourseTool: TrainingTool {
    public struct Input: ToolInput {
        public var courseID: UUID
        /// Where the new course begins, in meters along the old one.
        public var startMeters: Double
        /// Where it ends.
        public var endMeters: Double
        public var name: String

        public init(courseID: UUID, startMeters: Double, endMeters: Double, name: String) {
            self.courseID = courseID
            self.startMeters = startMeters
            self.endMeters = endMeters
            self.name = name
        }

        public static let example = Input(
            courseID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, startMeters: 300, endMeters: 4_000,
            name: "Hill loop – test segment")
    }

    public typealias Output = CourseToolOutput

    public static let name = "cut_course"
    public static let description = """
        Makes a new course from the part of one between startMeters and endMeters, for example a test segment or a shorter \
        course; the old one stays. It is saved at once, not drafted, and there is no tool to delete a course, so make only \
        what the athlete asked for.
        """
    public static let isMutating = true

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let name = try DraftSupport.checkName(input.name)
        let model = try ToolCourses.model(context)
        let course = try await ToolCourses.course(input.courseID, context)
        try ToolCourses.checkPart(from: input.startMeters, to: input.endMeters, of: course.distanceMeters)
        return try await ToolCourses.writes.run {
            try await ToolCourses.refuseTwin(named: name, context)
            return Output(try await model.makeTestSegment(
                from: course.id, start: input.startMeters, end: input.endMeters, name: name))
        }
    }
}

/// `create_course_from_activity`: a course of a recorded run, saved at once.
public struct CreateCourseFromActivityTool: TrainingTool {
    public struct Input: ToolInput {
        /// An id from `list_activities`.
        public var activityID: UUID
        public var name: String
        /// Where the course begins, in meters along the track; its start when left out.
        public var startMeters: Double?
        /// Where it ends; the track's end when left out.
        public var endMeters: Double?

        public init(activityID: UUID, name: String, startMeters: Double? = nil, endMeters: Double? = nil) {
            self.activityID = activityID
            self.name = name
            self.startMeters = startMeters
            self.endMeters = endMeters
        }

        public static let example = Input(
            activityID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, name: "Hill climb", startMeters: 0,
            endMeters: 4_000)
    }

    public typealias Output = CourseToolOutput

    public static let name = "create_course_from_activity"
    public static let description = """
        Makes a course of a recorded activity's track, or of the part between startMeters and endMeters. It is saved at \
        once, not drafted, and there is no tool to delete a course, so make only what the athlete asked for.
        """
    public static let isMutating = true

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let name = try DraftSupport.checkName(input.name)
        let model = try ToolCourses.model(context)
        let start = input.startMeters, end = input.endMeters
        // Bounds that can't be right for any track, before a course is made of them.
        try ToolCourses.checkPart(from: start, to: end, of: .greatestFiniteMagnitude)
        let activityID = input.activityID
        return try await ToolCourses.writes.run {
            try await ToolCourses.refuseTwin(named: name, context)
            guard let course = try await model.makeCourse(fromActivity: activityID, named: name, start: start, end: end)
            else { throw DraftRefused("There is no activity \(activityID.uuidString) with a route on this Mac.") }
            return Output(course)
        }
    }
}

/// `set_template_course`: a performance test's default course and test segment, saved at once.
public struct SetTemplateCourseTool: TrainingTool {
    public enum Field: String, Codable, ToolEnumSchema {
        case course, testSegment
    }

    public struct Input: ToolInput {
        /// A test's `templateID` from `list_workouts`.
        public var templateID: UUID
        public var courseID: UUID?
        public var testSegmentID: UUID?
        /// What to take off.
        public var clear: [Field]?

        public init(templateID: UUID, courseID: UUID? = nil, testSegmentID: UUID? = nil, clear: [Field]? = nil) {
            self.templateID = templateID
            self.courseID = courseID
            self.testSegmentID = testSegmentID
            self.clear = clear
        }

        public static let example = Input(
            templateID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            courseID: UUID(uuidString: "00000000-0000-0000-0000-000000000002"),
            testSegmentID: UUID(uuidString: "00000000-0000-0000-0000-000000000003"), clear: [])
    }

    public struct Output: Codable, Sendable, Equatable {
        public var defaultCourseID: UUID?
        public var defaultTestSegmentID: UUID?
        /// Whether the default course contains the default segment; `nil` without both.
        public var segmentIsOnCourse: Bool?
    }

    public static let name = "set_template_course"
    public static let description = """
        Sets a performance test's default course and test segment (the timed part of the course), which planned tests \
        follow unless they have their own. It is saved at once, not drafted. A course that doesn't contain the segment is \
        refused; a segment that isn't on the course is saved, with segmentIsOnCourse false: tell the athlete.
        """
    public static let isMutating = true

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let model = try ToolCourses.model(context)
        guard let store = context.stores.courseStore else { throw DraftRefused("There are no courses here.") }
        guard try await TestWorkouts.templates(context).contains(where: { $0.id == input.templateID }) else {
            throw DraftRefused("\(input.templateID.uuidString) is not a performance test. Use a templateID from list_workouts.")
        }
        let cleared = Set(input.clear ?? [])
        guard !(input.courseID != nil && cleared.contains(.course)),
              !(input.testSegmentID != nil && cleared.contains(.testSegment)) else {
            throw DraftRefused("Either set or clear a value, not both.")
        }
        guard input.courseID != nil || input.testSegmentID != nil || !cleared.isEmpty else {
            throw DraftRefused("Give courseID, testSegmentID or clear.")
        }
        var segmentID = try await store.templateTestSegments()[input.templateID]
        if cleared.contains(.testSegment) { segmentID = nil }
        if let id = input.testSegmentID { segmentID = try await ToolCourses.course(id, context).id }
        // Checked before anything is saved, so that a refusal leaves both as they were.
        if let courseID = input.courseID {
            let course = try await ToolCourses.course(courseID, context)
            if let segmentID, let segment = try await store.course(id: segmentID), course.range(of: segment.points) == nil {
                throw DraftRefused(
                    "The course doesn't contain the test segment '\(segment.name)'. get_course with testSegmentID says where it misses it.")
            }
        }
        // The segment first: the course is then checked against the new one.
        if input.testSegmentID != nil || cleared.contains(.testSegment) {
            try await model.setDefaultTestSegment(segmentID, forTemplate: input.templateID)
        }
        if input.courseID != nil || cleared.contains(.course) {
            try await model.setDefaultCourse(input.courseID, forTemplate: input.templateID)
        }
        let courseID = try await store.templateCourseDefaults()[input.templateID]
        var isOn: Bool?
        if let courseID, let segmentID, let course = try await store.course(id: courseID),
           let segment = try await store.course(id: segmentID) {
            isOn = course.range(of: segment.points) != nil
        }
        return Output(defaultCourseID: courseID, defaultTestSegmentID: segmentID, segmentIsOnCourse: isOn)
    }
}
