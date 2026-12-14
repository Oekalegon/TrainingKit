import Foundation
import Testing
@testable import TrainingCore

@MainActor
@Suite("Editing an activity (IOS-119)", .serialized)
struct ActivityEditingTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private struct StubImporter: ActivityImporting {
        let activities: [Activity]
        func importActivities(since anchor: ImportAnchor?) async throws -> ImportResult {
            ImportResult(upserted: activities, deletedSources: [], anchor: nil)
        }
    }

    private func makeModel() -> (InMemoryStore, TrainingModel) {
        let store = InMemoryStore()
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store,
            cycleStore: store, raceStore: store, athleteStore: store
        )
        return (store, TrainingModel(stores: stores, athlete: .fixture()))
    }

    private func imported() -> Activity {
        Activity(source: .healthKit(UUID()), sport: .running, venue: .outdoor(nil), start: start, duration: 1800)
    }

    @Test("an edit is stored trimmed, with empty text as none, and survives a re-import")
    func editSurvivesReimport() async throws {
        let (store, model) = makeModel()
        let activity = imported()
        try await model.importActivities(from: StubImporter(activities: [activity]), asOf: start)

        let edited = try await model.editActivity(
            id: activity.id, sport: .running, venue: .outdoor(nil), title: "  Forest loop ", perceivedExertion: 14,
            notes: " \n", tags: nil, shoeID: nil, asOf: start)
        #expect(edited?.title == "Forest loop")
        #expect(edited?.notes == nil)
        #expect(edited?.perceivedExertion == 10)
        #expect(edited?.isSportEdited == false)

        try await model.importActivities(from: StubImporter(activities: [activity]), asOf: start)
        let stored = try #require(try await store.activity(id: activity.id))
        #expect(stored.title == "Forest loop")
        #expect(stored.perceivedExertion == 10)
    }

    @Test("a changed sport marks the activity edited")
    func sportMarksEdited() async throws {
        let (store, model) = makeModel()
        let activity = imported()
        try await model.importActivities(from: StubImporter(activities: [activity]), asOf: start)

        try await model.editActivity(
            id: activity.id, sport: .walking, venue: .outdoor(nil), title: nil, perceivedExertion: nil, notes: "Slow",
            tags: nil, shoeID: nil, asOf: start)

        let stored = try #require(try await store.activity(id: activity.id))
        #expect(stored.sport == .walking)
        #expect(stored.isSportEdited)
        #expect(stored.notes == "Slow")
    }

    @Test("the map type is stored with the activity, survives a re-import and is cleared with nil (IOS-149)")
    func mapTypeSurvivesReimport() async throws {
        let (store, model) = makeModel()
        let activity = imported()
        try await model.importActivities(from: StubImporter(activities: [activity]), asOf: start)

        try await model.setMapType("winter", forActivityID: activity.id)
        #expect(model.activities.first { $0.id == activity.id }?.mapType == "winter")
        try await model.importActivities(from: StubImporter(activities: [activity]), asOf: start)
        #expect(try await store.activity(id: activity.id)?.mapType == "winter")

        try await model.setMapType(nil, forActivityID: activity.id)
        #expect(try await store.activity(id: activity.id)?.mapType == nil)
    }

    @MainActor
    @Test("a map type chosen on a joined activity stays through a rebuild, over a piece's (IOS-149)")
    func mapTypeSurvivesJoinRebuild() async throws {
        let (store, model) = makeModel()
        var first = Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 1800)
        first.mapType = "dark"
        let second = Activity(
            source: .healthKit(UUID()), sport: .running, start: start.addingTimeInterval(2000), duration: 1800)
        try await model.importActivities(from: StubImporter(activities: [first, second]), asOf: start)
        let joinedID = try #require(try await model.joinActivities(first.id, second.id, asOf: start))
        #expect(try await store.activity(id: joinedID)?.mapType == "dark")
        try await model.setMapType("automatic", forActivityID: joinedID)

        // A re-imported piece rebuilds the join.
        try await model.importActivities(from: StubImporter(activities: [first]), asOf: start)

        #expect(try await store.activity(id: joinedID)?.mapType == "automatic")
    }

    @Test("an activity saved before the map type has none")
    func mapTypeLegacyPayload() throws {
        let activity = Activity(source: .manual, sport: .running, start: start, duration: 1800)
        var object = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(activity)) as? [String: Any])
        object["mapType"] = nil
        let decoded = try JSONDecoder().decode(Activity.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.mapType == nil)
        #expect(decoded.id == activity.id)
    }

    @Test("a join keeps the first piece's map type that has one")
    func joinKeepsMapType() {
        let first = imported()
        var second = imported()
        second.start = start.addingTimeInterval(2000)
        second.mapType = "dark"

        #expect(Activity.joined([first, second])?.mapType == "dark")
    }

    @Test("a join takes the pieces' title and both notes")
    func joinKeepsText() {
        var first = imported()
        first.notes = "Warm"
        var second = imported()
        second.start = start.addingTimeInterval(2000)
        second.title = "Long run"
        second.notes = "Rain"

        let joined = Activity.joined([first, second])

        #expect(joined?.title == "Long run")
        #expect(joined?.notes == "Warm\nRain")
    }

    @Test("title and notes round-trip through coding")
    func coding() throws {
        var activity = imported()
        activity.title = "Race"
        activity.notes = "Windy"

        let decoded = try JSONDecoder().decode(Activity.self, from: JSONEncoder().encode(activity))

        #expect(decoded == activity)
        #expect(ActivityListItem(decoded).title == "Race")
    }
}
