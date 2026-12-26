import Foundation
import Testing
@testable import TrainingCore

@Suite("Cycle notes")
struct TrainingCycleNotesTests {
    private let day = Date(timeIntervalSince1970: 1_699_920_000)

    private func cycle(notes: String? = nil) -> TrainingCycle {
        TrainingCycle(level: .macro, phase: .base, name: "Macro", dateRange: day...day.addingTimeInterval(6 * 86_400), notes: notes)
    }

    @Test("notes are trimmed, and blank notes are none")
    func normalized() {
        #expect(cycle(notes: "  Build the long run\n").notes == "Build the long run")
        #expect(cycle(notes: " \n ").notes == nil)
    }

    @Test("notes survive encoding, and a cycle stored before them decodes without any")
    func coding() throws {
        let noted = try JSONEncoder().encode(cycle(notes: "Recovery"))
        #expect(try JSONDecoder().decode(TrainingCycle.self, from: noted).notes == "Recovery")
        let plain = try JSONEncoder().encode(cycle())
        #expect(!String(decoding: plain, as: UTF8.self).contains("notes"))
        #expect(try JSONDecoder().decode(TrainingCycle.self, from: plain).notes == nil)
    }

    @MainActor
    @Test("notes are set on and taken off a cycle, and the loaded list follows")
    func setNotes() async throws {
        let store = InMemoryStore()
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store, athleteStore: store)
        let model = TrainingModel(stores: stores, athlete: .fixture())
        let stored = cycle()
        try await store.upsert([stored])
        try await model.load(in: day...day.addingTimeInterval(86_400), asOf: day)

        try await model.setNotes(" Hills this block ", forCycle: stored.id)
        #expect(model.cycles.first?.notes == "Hills this block")
        #expect(try await store.cycle(id: stored.id)?.notes == "Hills this block")

        try await model.setNotes("  ", forCycle: stored.id)
        #expect(model.cycles.first?.notes == nil)
        try await model.setNotes("x", forCycle: UUID())
    }
}
