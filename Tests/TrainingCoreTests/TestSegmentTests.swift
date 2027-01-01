import Foundation
import Testing
@testable import TrainingCore

@Suite("Test segments")
@MainActor
struct TestSegmentTests {
    private let day = Date(timeIntervalSince1970: 1_700_000_000)
    private let template = BuiltInWorkoutTemplates.climbTimeTrial

    /// A straight line north, about 1.1 km for every 0.01 degree.
    private static func north(_ from: Double, _ to: Double, longitude: Double = 11) -> [CoursePoint] {
        let count = Int((abs(to - from) / 0.001).rounded())
        return (0...count).map {
            CoursePoint(latitude: from + (to - from) * Double($0) / Double(count), longitude: longitude)
        }
    }

    private func course(_ points: [CoursePoint]) -> Course { Course(name: "C", points: points, source: .gpx) }

    @Test("a course contains a part of itself, where it lies")
    func contains() throws {
        let range = try #require(course(Self.north(60, 60.03)).range(of: Self.north(60.01, 60.02)))
        #expect(abs(range.lowerBound - 1112) < 5)
        #expect(abs(range.upperBound - 2224) < 5)
    }

    @Test("a segment run the other way, beside the course or past its end isn't on it")
    func notContained() {
        let line = course(Self.north(60, 60.02))
        #expect(line.range(of: Self.north(60.015, 60.005)) == nil)
        #expect(line.range(of: Self.north(60.005, 60.015, longitude: 11.002)) == nil)
        #expect(line.range(of: Self.north(60.01, 60.03)) == nil)
    }

    @Test("a course out and back contains the climb in both directions, once each")
    func outAndBack() throws {
        let line = course(Self.north(60, 60.02) + Self.north(60.02, 60))
        let up = try #require(line.range(of: Self.north(60.005, 60.015)))
        let down = try #require(line.range(of: Self.north(60.015, 60.005)))
        #expect(up.upperBound < down.lowerBound)
    }

    @Test("a descent starting just below the turnaround of an out and back is on it")
    func descentFromTheTop() throws {
        let line = course(Self.north(60, 60.02) + Self.north(60.02, 60))
        let range = try #require(line.range(of: Self.north(60.0199, 60.01)))
        #expect(abs(range.upperBound - 3336) < 5)
    }

    @Test("a section is cut with its ends interpolated")
    func section() {
        let points = course(Self.north(60, 60.02)).section(from: 500, to: 1500)
        #expect(abs(course(points).distanceMeters - 1000) < 1)
        #expect(course(Self.north(60, 60.02)).section(from: 5000, to: 6000).isEmpty)
    }

    /// A model with a climb there and back, another road, a segment on the climb and a plan of the climb test.
    private func makeModel() async throws -> (TrainingModel, climb: UUID, other: UUID, segment: UUID, PlannedActivity) {
        let store = InMemoryStore()
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store,
            cycleStore: store, raceStore: store, athleteStore: store, courseStore: store
        )
        let model = TrainingModel(stores: stores, athlete: .fixture(maxHeartRateBPM: 178))
        let climb = try await model.save(course(Self.north(60, 60.02) + Self.north(60.02, 60)))
        let other = try await model.save(course(Self.north(61, 61.02)))
        let segment = try await model.makeTestSegment(from: climb.id, start: 200, end: 1800)
        let workout = try template.instantiate()
        let plan = PlannedActivity(workoutID: workout.id, date: day)
        try await model.add(workout)
        try await model.add(plan)
        return (model, climb.id, other.id, segment.id, plan)
    }

    private func current(_ model: TrainingModel, _ plan: PlannedActivity) -> PlannedActivity {
        model.plans.first { $0.id == plan.id } ?? plan
    }

    @Test("a plan follows its template's segment and can override or decline it")
    func inheritance() async throws {
        let (model, climb, other, segment, plan) = try await makeModel()
        try await model.setDefaultCourse(climb, forTemplate: template.id)
        try await model.setDefaultTestSegment(segment, forTemplate: template.id)
        let followed = try #require(try await model.testSegment(for: current(model, plan)))
        #expect(followed.segmentID == segment)
        #expect(followed.range != nil)

        try await model.setTestSegment(other, forPlan: plan.id)
        #expect(model.testSegmentID(for: current(model, plan)) == other)

        try await model.setTestSegment(PlannedActivity.noCourseID, forPlan: plan.id)
        #expect(model.testSegmentID(for: current(model, plan)) == nil)

        try await model.setTestSegment(nil, forPlan: plan.id)
        #expect(model.testSegmentID(for: current(model, plan)) == segment)
    }

    @Test("a course without the segment can't become the template's default")
    func templateRefuses() async throws {
        let (model, _, other, segment, _) = try await makeModel()
        try await model.setDefaultTestSegment(segment, forTemplate: template.id)

        await #expect(throws: CourseStoreError.testSegmentNotOnCourse) {
            try await model.setDefaultCourse(other, forTemplate: template.id)
        }
        #expect(model.templateCourseDefaults.isEmpty)
    }

    @Test("a plan takes a course without the template's segment, but not without its own")
    func planRefusesOwnOnly() async throws {
        let (model, climb, other, segment, plan) = try await makeModel()
        try await model.setDefaultTestSegment(segment, forTemplate: template.id)

        try await model.setCourse(other, forPlan: plan.id)
        let match = try #require(try await model.testSegment(for: current(model, plan)))
        #expect(match.range == nil)

        try await model.setCourse(climb, forPlan: plan.id)
        try await model.setTestSegment(segment, forPlan: plan.id)
        await #expect(throws: CourseStoreError.testSegmentNotOnCourse) {
            try await model.setCourse(other, forPlan: plan.id)
        }
    }

    @Test("deleting the segment takes it off templates and plans")
    func deletion() async throws {
        let (model, _, _, segment, plan) = try await makeModel()
        try await model.setDefaultTestSegment(segment, forTemplate: template.id)
        try await model.setTestSegment(segment, forPlan: plan.id)

        try await model.deleteCourse(id: segment)

        #expect(model.templateTestSegments.isEmpty)
        #expect(current(model, plan).testSegmentID == nil)
    }

    @Test("deleting a template takes its segment off")
    func templateDeletion() async throws {
        let store = InMemoryStore()
        let model = TrainingModel(
            stores: StoreSet(
                activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store,
                athleteStore: store, templateStore: store, courseStore: store
            ),
            athlete: .fixture(maxHeartRateBPM: 178)
        )
        let segment = try await model.save(course(Self.north(60, 60.01)))
        let own = WorkoutTemplate(name: "Own climb", sport: .running, parameters: [], blocks: template.blocks)
        try await model.add(own)
        try await model.setDefaultTestSegment(segment.id, forTemplate: own.id)

        try await model.deleteTemplate(id: own.id)

        #expect(model.templateTestSegments.isEmpty)
    }

    @Test("a done plan keeps the segment it followed")
    func donePlansKeep() async throws {
        let (model, _, other, segment, plan) = try await makeModel()
        try await model.setDefaultTestSegment(segment, forTemplate: template.id)
        var done = current(model, plan)
        done.completedActivityID = UUID()
        try await model.add(done)

        try await model.setDefaultTestSegment(other, forTemplate: template.id)

        #expect(model.testSegmentID(for: current(model, plan)) == segment)
    }
}
