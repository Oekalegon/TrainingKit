import Foundation
import Testing
@testable import TrainingCore

@Suite("Planned activity notes")
struct PlannedActivityNotesTests {
    private let day = Date(timeIntervalSince1970: 1_699_920_000)

    @Test("notes are trimmed, and blank notes are none")
    func normalized() {
        #expect(PlannedActivity(workoutID: UUID(), date: day, notes: "  Fuel early\nStrides \n").notes == "Fuel early\nStrides")
        #expect(PlannedActivity(workoutID: UUID(), date: day, notes: " \n ").notes == nil)
    }

    @Test("a plan stored before notes existed decodes without any")
    func decodesWithoutNotes() throws {
        let data = try JSONEncoder().encode(PlannedActivity(workoutID: UUID(), date: day))
        #expect(!String(decoding: data, as: UTF8.self).contains("notes"))
        #expect(try JSONDecoder().decode(PlannedActivity.self, from: data).notes == nil)
    }

    @MainActor
    @Test("notes are set on and taken off a plan, and the loaded list follows")
    func setNotes() async throws {
        let store = InMemoryStore()
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store, athleteStore: store)
        let model = TrainingModel(stores: stores, athlete: .fixture())
        let plan = PlannedActivity(workoutID: UUID(), date: day, completedActivityID: UUID())
        try await store.upsert([plan])
        try await model.load(in: day.addingTimeInterval(-86_400)...day.addingTimeInterval(86_400), asOf: day)

        try await model.setNotes(" Drive up first ", forPlan: plan.id)
        #expect(model.plans.first?.notes == "Drive up first")
        #expect(try await store.plan(id: plan.id)?.notes == "Drive up first")
        #expect(try await store.plan(id: plan.id)?.completedActivityID == plan.completedActivityID)

        try await model.setNotes("  ", forPlan: plan.id)
        #expect(model.plans.first?.notes == nil)
        try await model.setNotes("x", forPlan: UUID())
    }
}
