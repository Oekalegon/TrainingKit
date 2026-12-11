import Foundation
import Testing
@testable import TrainingCore

@Suite("Activity tags")
struct ActivityTagTests {
    private let start = Date(timeIntervalSince1970: 1_760_000_000)

    private func activity(tags: [ActivityTag]? = nil) -> Activity {
        Activity(source: .manual, sport: .running, start: start, duration: 1800, tags: tags)
    }

    @Test("typed text is trimmed, empty is none, and a built-in spelling is that tag")
    func typed() {
        #expect(ActivityTag("  ") == nil)
        #expect(ActivityTag(" Hills ")?.name == "Hills")
        #expect(ActivityTag("Long run") == .longRun)
        #expect(ActivityTag("RACE")?.name == "race")
        #expect(ActivityTag("hills") == ActivityTag("Hills"))
    }

    @Test("every planned workout is a workout, except a long run, a race and a recovery")
    func sessionTypes() {
        #expect(ActivityTag(sessionType: .long) == .longRun)
        #expect(ActivityTag(sessionType: .race) == .race)
        #expect(ActivityTag(sessionType: .recovery) == .recovery)
        for type in [SessionType.easy, .interval, .tempo, .hillRepeats, nil] as [SessionType?] {
            #expect(ActivityTag(sessionType: type) == .workout)
        }
    }

    @Test("repeats are dropped and the built-in ones come first")
    func normalized() throws {
        let hills = try #require(ActivityTag("Hills"))
        #expect(ActivityTag.normalized([hills, .recovery, .race, hills]) == [.race, .recovery, hills])
    }

    @Test("tags round-trip, and none chosen stays different from all removed")
    func coding() throws {
        for tags in [nil, [], [ActivityTag.longRun]] as [[ActivityTag]?] {
            let activity = activity(tags: tags)
            let decoded = try JSONDecoder().decode(Activity.self, from: JSONEncoder().encode(activity))
            #expect(decoded.tags == tags)
            #expect(ActivityListItem(decoded).tags == tags)
        }
    }

    @Test("a join takes both pieces' tags, and none when neither chose any")
    func joined() throws {
        let hills = try #require(ActivityTag("Hills"))
        var second = activity(tags: [hills])
        second.start = start.addingTimeInterval(2000)

        #expect(Activity.joined([activity(tags: [.race]), second])?.tags == [.race, hills])
        #expect(Activity.joined([activity(), activity()])?.tags == nil)
    }

    @MainActor
    @Test("the linked plan's tag applies until the athlete chooses")
    func fromPlan() {
        let store = InMemoryStore()
        let model = TrainingModel(
            stores: StoreSet(
                activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store,
                athleteStore: store),
            athlete: .fixture())
        let workout = StructuredWorkout(name: "Long", sport: .running, blocks: [], sessionType: .long)
        let plan = PlannedActivity(workoutID: workout.id, date: start)

        func tags(chosen: [ActivityTag]?, link: UUID?) -> [ActivityTag] {
            model.tags(chosen: chosen, linkedPlanID: link, plans: [plan], workouts: [workout], templates: [])
        }
        #expect(tags(chosen: nil, link: plan.id) == [.longRun])
        #expect(tags(chosen: nil, link: nil) == [])
        #expect(tags(chosen: [], link: plan.id) == [])
        #expect(tags(chosen: [.race], link: plan.id) == [.race])
    }

    private struct StubImporter: ActivityImporting {
        let activities: [Activity]
        func importActivities(since anchor: ImportAnchor?) async throws -> ImportResult {
            ImportResult(upserted: activities, deletedSources: [], anchor: nil)
        }
    }

    @MainActor
    private func makeModel() -> (InMemoryStore, TrainingModel) {
        let store = InMemoryStore()
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store,
            athleteStore: store)
        return (store, TrainingModel(stores: stores, athlete: .fixture()))
    }

    @MainActor
    @Test("an edit stores each tag once, and a re-import keeps them")
    func editAndReimport() async throws {
        let (store, model) = makeModel()
        let hills = try #require(ActivityTag("Hills"))
        let imported = Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 1800)
        try await model.importActivities(from: StubImporter(activities: [imported]), asOf: start)

        try await model.editActivity(
            id: imported.id, sport: .running, venue: nil, title: nil, perceivedExertion: nil, notes: nil,
            tags: [hills, .race, hills], shoeID: nil, asOf: start)
        try await model.importActivities(from: StubImporter(activities: [imported]), asOf: start)

        #expect(try await store.activity(id: imported.id)?.tags == [.race, hills])
    }

    @MainActor
    @Test("tags chosen on a joined activity stay through a rebuild")
    func joinRebuild() async throws {
        let (store, model) = makeModel()
        let first = Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 1800)
        let second = Activity(
            source: .healthKit(UUID()), sport: .running, start: start.addingTimeInterval(2000), duration: 1800)
        try await model.importActivities(from: StubImporter(activities: [first, second]), asOf: start)
        let joinedID = try #require(try await model.joinActivities(first.id, second.id, asOf: start))
        try await model.editActivity(
            id: joinedID, sport: .running, venue: nil, title: nil, perceivedExertion: nil, notes: nil,
            tags: [.recovery], shoeID: nil, asOf: start)

        // A re-imported piece rebuilds the join.
        try await model.importActivities(from: StubImporter(activities: [first]), asOf: start)

        #expect(try await store.activity(id: joinedID)?.tags == [.recovery])
    }

    @MainActor
    @Test("a loaded plan gives its activity the tag")
    func loadedPlan() async throws {
        let (_, model) = makeModel()
        let workout = StructuredWorkout(name: "Long", sport: .running, blocks: [], sessionType: .long)
        try await model.add(workout, asOf: start)
        let plan = PlannedActivity(workoutID: workout.id, date: start)
        try await model.add(plan, asOf: start)
        try await model.load(in: start...start.addingTimeInterval(86400), asOf: start)

        let linked = Activity(source: .manual, sport: .running, start: start, duration: 1800, linkedPlanID: plan.id)
        #expect(model.tags(for: linked) == [.longRun])
    }

    @MainActor
    @Test("a template's tags win over its session type, for workouts already planned too (IOS-148)")
    func templateTags() throws {
        let (_, model) = makeModel()
        var template = WorkoutTemplate(name: "Sunday", sport: .running, parameters: [], blocks: [])
        let workout = try template.instantiate()
        let plan = PlannedActivity(workoutID: workout.id, date: start)
        func tags() -> [ActivityTag] {
            model.tags(chosen: nil, linkedPlanID: plan.id, plans: [plan], workouts: [workout], templates: [template])
        }
        #expect(tags() == [.workout])
        template.tags = [.longRun]
        #expect(tags() == [.longRun])
        template.tags = []
        #expect(tags().isEmpty)
    }

    @Test("a template keeps its tags through coding, and reads without them (IOS-148)")
    func templateCoding() throws {
        var template = WorkoutTemplate(name: "Sunday", sport: .running, parameters: [], blocks: [])
        let plain = try JSONDecoder().decode(WorkoutTemplate.self, from: JSONEncoder().encode(template))
        #expect(plain.tags == nil)
        template.tags = [.longRun]
        let tagged = try JSONDecoder().decode(WorkoutTemplate.self, from: JSONEncoder().encode(template))
        #expect(tagged.tags == [.longRun])
    }
}
