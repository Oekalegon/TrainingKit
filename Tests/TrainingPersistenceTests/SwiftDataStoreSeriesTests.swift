import Foundation
import SwiftData
import Testing
import TrainingCore
@testable import TrainingPersistence

@Suite("SwiftData series")
struct SwiftDataStoreSeriesTests {
    @Test("activities are listed until both series are set, and the series round-trip")
    func listAndSet() async throws {
        let container = try TestContainers.make(cloudKitDatabase: .none, isStoredInMemoryOnly: true)
        let store = SwiftDataStore(modelContainer: container)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let activity = Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 600)
        try await store.upsert([activity])
        #expect(try await store.activitiesMissingSeries() == [MissingSeries(
            activityID: activity.id, source: activity.source, start: start, lacksElevation: true, lacksCadence: true
        )])

        let elevation = [ElevationSample(time: start, meters: 3)]
        #expect(try await store.setSeries([activity.id: SeriesUpdate(elevationSamples: elevation)]) == 1)
        #expect(try await store.activitiesMissingSeries().map(\.lacksElevation) == [false])

        let cadence = [CadenceSample(time: start, perMinute: 172)]
        #expect(try await store.setSeries([activity.id: SeriesUpdate(cadenceSamples: cadence), UUID(): SeriesUpdate()]) == 1)
        #expect(try await store.activitiesMissingSeries().isEmpty)
        let result = try await store.activity(id: activity.id)
        #expect(result?.elevationSamples == elevation)
        #expect(result?.cadenceSamples == cadence)
    }
}
