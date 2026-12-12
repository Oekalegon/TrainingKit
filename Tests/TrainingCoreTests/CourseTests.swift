import Foundation
import Testing
@testable import TrainingCore

@Suite("Courses (IOS-156)")
struct CourseTests {
    private let day = Date(timeIntervalSince1970: 1_800_000_000)

    private func course(_ name: String = "Canal loop", altitudes: [Double?] = [1, 2, 3]) -> Course {
        var points: [CoursePoint] = []
        for (index, altitude) in altitudes.enumerated() {
            points.append(CoursePoint(latitude: 52 + Double(index) / 100, longitude: 5, altitude: altitude))
        }
        return Course(name: name, points: points, source: .gpx, modifiedAt: day)
    }

    @MainActor
    private func makeModel(courses: Bool = true) -> (InMemoryStore, TrainingModel) {
        let store = InMemoryStore()
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store,
            athleteStore: store, courseStore: courses ? store : nil)
        return (store, TrainingModel(stores: stores, athlete: .fixture()))
    }

    // MARK: The course

    @Test("the distance runs over the valid points, about 1.11 km for a hundredth of a degree of latitude")
    func distance() {
        let course = course()
        #expect(abs(course.distanceMeters - 2_223.9) < 1)
        var withBadPoint = course
        withBadPoint.points.insert(CoursePoint(latitude: .nan, longitude: 5), at: 1)
        #expect(abs(withBadPoint.distanceMeters - course.distanceMeters) < 0.001)
        #expect(Course(name: "", points: [], source: .drawn).distanceMeters == 0)
    }

    @Test("a course has elevation only when every valid point has a height")
    func elevation() {
        #expect(course().hasElevation)
        #expect(!course(altitudes: [1, nil, 3]).hasElevation)
        #expect(!Course(name: "", points: [], source: .drawn).hasElevation)
    }

    @Test("the bounds enclose the valid points, and the summary carries the distance and count")
    func boundsAndSummary() {
        let course = course()
        #expect(course.geographicBounds == GeographicBounds(minLatitude: 52, maxLatitude: 52.02, minLongitude: 5, maxLongitude: 5))
        #expect(course.summary.distanceMeters == course.distanceMeters)
        #expect(course.summary.pointCount == 3)
        #expect(course.summary.name == "Canal loop")
    }

    // MARK: Coding

    @Test("a plan and a race keep their course through coding, and old or odd data reads as none")
    func coding() throws {
        let courseID = UUID()
        let plan = PlannedActivity(workoutID: UUID(), date: day, courseID: courseID)
        let race = Race(name: "Half", date: day, priority: .primary, distanceMeters: 21_097.5, courseID: courseID)
        #expect(try JSONDecoder().decode(PlannedActivity.self, from: JSONEncoder().encode(plan)) == plan)
        #expect(try JSONDecoder().decode(Race.self, from: JSONEncoder().encode(race)) == race)

        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(race)) as? [String: Any])
        json.removeValue(forKey: "courseID")
        #expect(try JSONDecoder().decode(Race.self, from: JSONSerialization.data(withJSONObject: json)).courseID == nil)
        json["courseID"] = 42
        #expect(try JSONDecoder().decode(Race.self, from: JSONSerialization.data(withJSONObject: json)).courseID == nil)

        var planJSON = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(plan)) as? [String: Any])
        planJSON.removeValue(forKey: "courseID")
        #expect(try JSONDecoder().decode(PlannedActivity.self, from: JSONSerialization.data(withJSONObject: planJSON)).courseID == nil)
    }

    // MARK: The model

    @MainActor
    @Test("saving trims the name, names an empty one, stamps the time and keeps the list by name")
    func save() async throws {
        let (_, model) = makeModel()
        let later = day.addingTimeInterval(60)
        let saved = try await model.save(course("  Zuid  "), asOf: later)
        #expect(saved.name == "Zuid")
        #expect(saved.modifiedAt == later)
        try await model.save(course("   "), asOf: later)
        try await model.save(course("Amstel"), asOf: later)
        #expect(model.courses.map(\.name) == ["Amstel", TrainingModel.untitledCourseName, "Zuid"])
        #expect(try await model.course(id: saved.id) == saved)
    }

    @MainActor
    @Test("a course needs two valid points and a store")
    func saveRejects() async throws {
        let (_, model) = makeModel()
        await #expect(throws: CourseStoreError.tooFewPoints) {
            try await model.save(course(altitudes: [1]))
        }
        var oneValid = course(altitudes: [1, 2])
        oneValid.points[1].latitude = 200
        await #expect(throws: CourseStoreError.tooFewPoints) { try await model.save(oneValid) }

        let (_, withoutStore) = makeModel(courses: false)
        await #expect(throws: CourseStoreError.notConfigured) { try await withoutStore.save(course()) }
        #expect(try await withoutStore.course(id: UUID()) == nil)
    }

    @MainActor
    @Test("renaming keeps the points, and an unknown course isn't found")
    func rename() async throws {
        let (_, model) = makeModel()
        let saved = try await model.save(course())
        try await model.renameCourse(id: saved.id, to: " Dijk ")
        let renamed = try #require(try await model.course(id: saved.id))
        #expect(renamed.name == "Dijk")
        #expect(renamed.points == saved.points)
        await #expect(throws: CourseStoreError.notFound) { try await model.renameCourse(id: UUID(), to: "x") }
    }

    @MainActor
    @Test("a course is set on and taken off a plan and a race, and the loaded lists follow")
    func setCourse() async throws {
        let (store, model) = makeModel()
        let saved = try await model.save(course())
        let plan = PlannedActivity(workoutID: UUID(), date: day)
        let race = Race(name: "10K", date: day, priority: .secondary, distanceMeters: 10_000)
        try await store.upsert([plan])
        try await store.upsert([race])
        try await model.load(in: day.addingTimeInterval(-86_400)...day.addingTimeInterval(86_400), asOf: day)

        try await model.setCourse(saved.id, forPlan: plan.id)
        try await model.setCourse(saved.id, forRace: race.id)
        #expect(model.plans.first?.courseID == saved.id)
        #expect(model.races.first?.courseID == saved.id)
        #expect(try await store.plan(id: plan.id)?.courseID == saved.id)

        try await model.setCourse(nil, forPlan: plan.id)
        #expect(model.plans.first?.courseID == nil)
        await #expect(throws: CourseStoreError.notFound) { try await model.setCourse(UUID(), forRace: race.id) }
        #expect(model.races.first?.courseID == saved.id)
        try await model.setCourse(saved.id, forPlan: UUID())
    }

    @MainActor
    @Test("a plan without a course shows the course of the most important race that day")
    func raceDayCourse() async throws {
        let (store, model) = makeModel()
        let own = UUID(), primary = UUID(), tertiary = UUID()
        try await store.upsert([
            Race(name: "Fun run", date: day, priority: .tertiary, distanceMeters: 5_000, courseID: tertiary),
            Race(name: "Goal", date: day, priority: .primary, distanceMeters: 42_195, courseID: primary),
            Race(name: "Next week", date: day.addingTimeInterval(7 * 86_400), priority: .primary, distanceMeters: 10_000, courseID: UUID()),
        ])
        try await model.load(in: day.addingTimeInterval(-86_400)...day.addingTimeInterval(8 * 86_400), asOf: day)
        let calendar = Calendar(identifier: .gregorian)
        #expect(model.courseID(for: PlannedActivity(workoutID: UUID(), date: day, courseID: own), calendar: calendar) == own)
        #expect(model.courseID(for: PlannedActivity(workoutID: UUID(), date: day.addingTimeInterval(3600)), calendar: calendar) == primary)
        #expect(model.courseID(for: PlannedActivity(workoutID: UUID(), date: day.addingTimeInterval(2 * 86_400)), calendar: calendar) == nil)
    }

    @MainActor
    @Test("a more important race without a course gives way to one with a course that day")
    func raceDayCourseSkipsRaceWithout() async throws {
        let (store, model) = makeModel()
        let tertiary = UUID()
        try await store.upsert([
            Race(name: "Goal", date: day, priority: .primary, distanceMeters: 42_195),
            Race(name: "Fun run", date: day, priority: .tertiary, distanceMeters: 5_000, courseID: tertiary),
        ])
        try await model.load(in: day.addingTimeInterval(-86_400)...day.addingTimeInterval(86_400), asOf: day)
        let plan = PlannedActivity(workoutID: UUID(), date: day)
        #expect(model.courseID(for: plan, calendar: Calendar(identifier: .gregorian)) == tertiary)
    }

    @MainActor
    @Test("deleting a course takes it off every plan and race and remembers the deletion")
    func delete() async throws {
        let (store, model) = makeModel()
        let saved = try await model.save(course())
        let kept = try await model.save(course("Other"))
        let farPlan = PlannedActivity(workoutID: UUID(), date: day.addingTimeInterval(100 * 86_400), courseID: saved.id)
        let plan = PlannedActivity(workoutID: UUID(), date: day, courseID: saved.id)
        let otherPlan = PlannedActivity(workoutID: UUID(), date: day, courseID: kept.id)
        let race = Race(name: "10K", date: day, priority: .secondary, distanceMeters: 10_000, courseID: saved.id)
        try await store.upsert([farPlan, plan, otherPlan])
        try await store.upsert([race])
        try await model.load(in: day.addingTimeInterval(-86_400)...day.addingTimeInterval(86_400), asOf: day)

        let deletedAt = day.addingTimeInterval(120)
        try await model.deleteCourse(id: saved.id, asOf: deletedAt)
        #expect(model.courses.map(\.id) == [kept.id])
        #expect(try await model.course(id: saved.id) == nil)
        #expect(try await store.courseDeletions() == [CourseDeletion(id: saved.id, deletedAt: deletedAt)])
        #expect(try await store.plan(id: farPlan.id)?.courseID == nil)
        #expect(model.plans.first { $0.id == plan.id }?.courseID == nil)
        #expect(model.plans.first { $0.id == otherPlan.id }?.courseID == kept.id)
        #expect(model.races.first?.courseID == nil)

        try await model.save(Course(id: saved.id, name: "Back", points: saved.points, source: .gpx))
        #expect(try await store.courseDeletions().isEmpty)
    }

    @MainActor
    @Test("a copied training plan keeps its workouts' courses")
    func copiedPlanKeepsCourse() async throws {
        let store = InMemoryStore()
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store,
            athleteStore: store, trainingPlanStore: store, courseStore: store)
        let model = TrainingModel(stores: stores, athlete: .fixture())
        let active = try await model.createTrainingPlan(named: "Marathon", status: .active, asOf: day)
        try await model.load(in: day.addingTimeInterval(-86_400)...day.addingTimeInterval(86_400), asOf: day)
        let courseID = UUID()
        try await model.add(PlannedActivity(workoutID: UUID(), date: day, planID: active.id, courseID: courseID), asOf: day)

        let copy = try await model.duplicateTrainingPlan(id: active.id, asOf: day)
        let copied = try await store.plans(in: Date.distantPast...Date.distantFuture).filter { $0.planID == copy.id }
        #expect(copied.map(\.courseID) == [courseID])
    }
}
