import Foundation
import Testing
import TrainingCore
import TrainingTools
@testable import TrainingToolsMCP

@Suite("How current the data is (KIT-25)")
struct DataFreshnessTests {
    /// The `dataAsOf` of one `get_athlete_profile` call.
    private func dataAsOf(activityStarts: [Date], lastPhoneLink: Date?) async throws -> [String: Any] {
        let store = InMemoryStore()
        let athlete = AthleteProfile(
            name: "Test", sex: .male, paceModel: PaceModel(thresholdPaceSecondsPerKilometer: 240),
            timeZone: TimeZone(identifier: "Europe/Amsterdam")!,
            heartRateZoneHistory: [])
        try await store.save(athlete)
        try await store.upsert(activityStarts.map {
            Activity(source: .manual, sport: .running, start: $0, duration: 3600)
        })
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store, athleteStore: store)
        let sandbox = try await PlanSandbox(snapshotOf: stores)
        let server = MCPServer(registry: .trainingReadTools()) {
            ToolContext(
                stores: stores, sandbox: sandbox, today: Date(timeIntervalSince1970: 1_800_000_000), athlete: athlete,
                lastPhoneLink: lastPhoneLink)
        }
        let request = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_athlete_profile","arguments":{}}}"#
        let data = try #require(await server.handle(Data(request.utf8)))
        let reply = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let result = try #require(reply["result"] as? [String: Any])
        let text = try #require(((result["content"] as? [[String: Any]])?.first)?["text"] as? String)
        let output = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        #expect(output["mainSport"] != nil, "the tool's own result is still there")
        return try #require(output["dataAsOf"] as? [String: Any])
    }

    @Test("a result says when the newest activity started and when the phone was last heard from, in the athlete's time")
    func both() async throws {
        let first = Date(timeIntervalSince1970: 1_790_000_000)
        let newest = Date(timeIntervalSince1970: 1_797_930_000)  // 2026-12-22 09:00 UTC
        let freshness = try await dataAsOf(activityStarts: [newest, first], lastPhoneLink: newest.addingTimeInterval(3600))

        #expect(freshness["latestActivityStart"] as? String == "2026-12-22T10:00:00+01:00")
        #expect(freshness["lastPhoneLink"] as? String == "2026-12-22T11:00:00+01:00")
    }

    @Test("what isn't known is left out")
    func unknown() async throws {
        let freshness = try await dataAsOf(activityStarts: [], lastPhoneLink: nil)

        #expect(freshness.isEmpty)
    }
}
