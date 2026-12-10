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
            model.tags(chosen: chosen, linkedPlanID: link, plans: [plan], workouts: [workout])
        }
        #expect(tags(chosen: nil, link: plan.id) == [.longRun])
        #expect(tags(chosen: nil, link: nil) == [])
        #expect(tags(chosen: [], link: plan.id) == [])
        #expect(tags(chosen: [.race], link: plan.id) == [.race])
    }
}
