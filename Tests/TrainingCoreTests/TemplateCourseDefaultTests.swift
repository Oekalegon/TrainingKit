import Foundation
import Testing
@testable import TrainingCore

@Suite("Template default courses")
@MainActor
struct TemplateCourseDefaultTests {
    private let day = Date(timeIntervalSince1970: 1_700_000_000)
    private let template = BuiltInWorkoutTemplates.climbTimeTrial

    /// A model with a course, a second one, and a plan of the climb test.
    private func makeModel() async throws -> (TrainingModel, first: UUID, second: UUID, PlannedActivity) {
        let store = InMemoryStore()
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store,
            cycleStore: store, raceStore: store, athleteStore: store, courseStore: store
        )
        let model = TrainingModel(stores: stores, athlete: .fixture(maxHeartRateBPM: 178))
        let points = [CoursePoint(latitude: 60, longitude: 11), CoursePoint(latitude: 60.01, longitude: 11)]
        let first = try await model.save(Course(name: "One", points: points, source: .gpx))
        let second = try await model.save(Course(name: "Two", points: points, source: .gpx))
        let workout = try template.instantiate()
        let plan = PlannedActivity(workoutID: workout.id, date: day)
        try await model.add(workout)
        try await model.add(plan)
        return (model, first.id, second.id, plan)
    }

    private func current(_ model: TrainingModel, _ plan: PlannedActivity) -> PlannedActivity {
        model.plans.first { $0.id == plan.id } ?? plan
    }

    @Test("a plan takes its template's default, over the race's course and under its own")
    func order() async throws {
        let (model, first, second, plan) = try await makeModel()
        var race = Race(name: "Race", date: day, priority: .primary, distanceMeters: 5000)
        race.courseID = second
        try await model.add(race)
        #expect(model.courseID(for: current(model, plan)) == second)

        try await model.setDefaultCourse(first, forTemplate: template.id)
        #expect(model.courseID(for: current(model, plan)) == first)

        try await model.setCourse(second, forPlan: plan.id)
        #expect(model.courseID(for: current(model, plan)) == second)
    }

    @Test("a plan can have no course although its template has a default")
    func declined() async throws {
        let (model, first, _, plan) = try await makeModel()
        try await model.setDefaultCourse(first, forTemplate: template.id)

        try await model.setCourse(PlannedActivity.noCourseID, forPlan: plan.id)
        #expect(model.courseID(for: current(model, plan)) == nil)

        try await model.setCourse(nil, forPlan: plan.id)
        #expect(model.courseID(for: current(model, plan)) == first)
    }

    @Test("a done plan keeps the course it followed when the default changes")
    func donePlansKeepTheirCourse() async throws {
        let (model, first, second, plan) = try await makeModel()
        try await model.setDefaultCourse(first, forTemplate: template.id)
        var done = current(model, plan)
        done.completedActivityID = UUID()
        try await model.add(done)

        try await model.setDefaultCourse(second, forTemplate: template.id)

        #expect(model.courseID(for: current(model, plan)) == first)
    }

    @Test("a plan still to be done follows a changed default")
    func comingPlansFollow() async throws {
        let (model, first, second, plan) = try await makeModel()
        try await model.setDefaultCourse(first, forTemplate: template.id)

        try await model.setDefaultCourse(second, forTemplate: template.id)

        #expect(model.courseID(for: current(model, plan)) == second)
    }

    @Test("deleting a course takes it off the templates that had it")
    func deletion() async throws {
        let (model, first, _, plan) = try await makeModel()
        try await model.setDefaultCourse(first, forTemplate: template.id)

        try await model.deleteCourse(id: first)

        #expect(model.templateCourseDefaults.isEmpty)
        #expect(model.courseID(for: current(model, plan)) == nil)
    }

    @Test("a course that doesn't exist can't be a default")
    func unknownCourse() async throws {
        let (model, _, _, _) = try await makeModel()

        await #expect(throws: CourseStoreError.notFound) {
            try await model.setDefaultCourse(UUID(), forTemplate: template.id)
        }
    }
}
