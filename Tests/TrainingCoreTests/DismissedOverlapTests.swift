import Foundation
import Testing
@testable import TrainingCore

@Suite("Dismissed overlaps")
@MainActor
struct DismissedOverlapTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func run(source: ActivitySource = .healthKit(UUID()), at offset: TimeInterval = 0) -> Activity {
        Activity(source: source, sport: .running, start: start.addingTimeInterval(offset), duration: 600)
    }

    private func model(_ store: InMemoryStore) -> TrainingModel {
        TrainingModel(
            stores: StoreSet(
                activityStore: store, planStore: store, workoutStore: store, cycleStore: store,
                raceStore: store, athleteStore: store
            ),
            athlete: .fixture()
        )
    }

    @Test("the pair is the same in either order, and survives a new activity id")
    func pair() {
        let first = run()
        let second = run()
        var reimported = first
        reimported = Activity(source: first.source, sport: first.sport, start: first.start, duration: first.duration)

        #expect(DismissedOverlap(first, second) == DismissedOverlap(second, reimported))
        #expect(DismissedOverlap(run(source: .manual), second) != DismissedOverlap(run(source: .manual), second))
    }

    @Test("a dismissed warning stays out of the advice, also after loading again; others stay")
    func dismiss() async throws {
        let store = InMemoryStore()
        let (first, second, third) = (run(), run(at: 700), run(at: 1_400))
        try await store.upsert([first, second, third])
        let range = start.addingTimeInterval(-86_400)...start.addingTimeInterval(86_400)
        let loaded = model(store)
        try await loaded.load(in: range, asOf: start)
        let before = loaded.overlapAdvice.count

        try await loaded.dismissOverlap(second.id, first.id)

        #expect(loaded.overlapAdvice.count == before - 1)
        let again = model(store)
        try await again.load(in: range, asOf: start)
        #expect(again.overlapAdvice.count == before - 1)
    }

    @Test("joining returns the joined activity's id")
    func joinedID() async throws {
        let store = InMemoryStore()
        let (first, second) = (run(), run(at: 700))
        try await store.upsert([first, second])
        let loaded = model(store)

        let id = try #require(try await loaded.joinActivities(first.id, second.id, asOf: start))

        #expect(try await store.components(ofJoinedActivity: id).map(\.id) == [first.id, second.id])
    }
}
