import Foundation
import Testing
import TrainingCore
import TrainingTools
@testable import TrainingToolsMCP

@Suite("Output size, privacy and the tool-call log (KIT-23)")
struct OutputPolicyTests {
    private static let today = Date(timeIntervalSince1970: 1_766_232_000)  // 2025-12-20T12:00:00Z

    private actor Recorder {
        var calls: [ToolCall] = []
        func record(_ call: ToolCall) { calls.append(call) }
    }

    private struct World {
        var server: MCPServer
        var recorder: Recorder
        var activityID: UUID
    }

    private func makeWorld(maximumResultBytes: Int = MCPServer.defaultMaximumResultBytes) async throws -> World {
        let store = InMemoryStore()
        let athlete = AthleteProfile(
            name: "Secretname", sex: .female, paceModel: PaceModel(thresholdPaceSecondsPerKilometer: 240),
            timeZone: TimeZone(identifier: "UTC")!,
            heartRateZoneHistory: [
                HeartRateZoneSettings(
                    effectiveDate: .distantPast, restingHeartRateBPM: 50, maxHeartRateBPM: 190, lactateThresholdHeartRateBPM: nil,
                    zoneMethod: .karvonen)
            ],
            dateOfBirth: Date(timeIntervalSince1970: 100_000_000))
        try await store.save(athlete)
        let start = Self.today.addingTimeInterval(-86_400)
        var activity = Activity(
            source: .manual, sport: .running, start: start, duration: 1_800, distanceMeters: 5_000,
            speed: (0..<1_800).map { SpeedSample(time: start.addingTimeInterval(Double($0)), metersPerSecond: 2.8) },
            geographicBounds: GeographicBounds(minLatitude: 59.912345, maxLatitude: 59.954321, minLongitude: 10.712345, maxLongitude: 10.754321))
        activity.notes = "Secretnote"
        try await store.upsert([activity])
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store, athleteStore: store)
        let sandbox = try await PlanSandbox(snapshotOf: stores)
        let recorder = Recorder()
        let server = MCPServer(
            registry: .trainingReadTools(), maximumResultBytes: maximumResultBytes, onCall: { await recorder.record($0) }
        ) {
            ToolContext(stores: stores, sandbox: sandbox, today: Self.today, athlete: athlete)
        }
        return World(server: server, recorder: recorder, activityID: activity.id)
    }

    private func call(_ server: MCPServer, _ name: String, _ arguments: String) async throws -> (text: String, isError: Bool) {
        let message = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"\#(name)","arguments":\#(arguments)}}"#
        let data = try #require(await server.handle(Data(message.utf8)))
        let reply = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let result = try #require(reply["result"] as? [String: Any])
        let text = try #require((result["content"] as? [[String: Any]])?.first?["text"] as? String)
        return (text, result["isError"] as? Bool == true)
    }

    @Test("no tool returns the name, sex, birth date, notes or location")
    func neverReturned() async throws {
        let world = try await makeWorld()
        let range = #""from":"2025-12-01","to":"2025-12-31""#
        var calls = [
            ("get_athlete_profile", "{}"), ("list_workouts", "{}"), ("explain_metric", #"{"metric":"tsb"}"#),
            ("get_activity", #"{"id":"\#(world.activityID)","streams":["heart_rate","speed"]}"#),
            ("compare_periods", #"{"aFrom":"2025-12-15","aTo":"2025-12-20","bFrom":"2025-12-08","bTo":"2025-12-14"}"#),
        ]
        for name in [
            "list_activities", "get_fitness_metrics", "list_planned_activities", "list_cycles", "list_races", "get_period_stats",
            "evaluate_plan", "get_load_status",
        ] {
            calls.append((name, name == "get_load_status" ? "{}" : "{\(range)}"))
        }
        #expect(Set(calls.map(\.0)) == Set(ToolRegistry.trainingReadTools().schemas().map(\.name)), "a new tool needs a line here")
        for (name, arguments) in calls {
            let result = try await call(world.server, name, arguments)
            #expect(!result.isError, "\(name): \(result.text)")
            for secret in ["Secretname", "Secretnote", "female", "1973", "59.9", "10.7", "latitude", "longitude", "dateOfBirth"] {
                #expect(!result.text.localizedCaseInsensitiveContains("\"\(secret)") && !result.text.contains(secret), "\(name) has \(secret)")
            }
        }
    }

    @Test("a result over the byte limit is an error that says how to narrow it")
    func byteLimit() async throws {
        let world = try await makeWorld(maximumResultBytes: 200)
        let result = try await call(world.server, "get_athlete_profile", "{}")
        #expect(result.isError && result.text.contains("limit of 200"))
        #expect(await world.recorder.calls.map(\.succeeded) == [false])
    }

    @Test("daily rows are limited to half a year; weekly ones are not")
    func dailyRows() async throws {
        let world = try await makeWorld()
        let year = #""from":"2025-01-01","to":"2025-12-31""#
        let daily = try await call(world.server, "get_fitness_metrics", "{\(year),\"resolution\":\"daily\"}")
        #expect(daily.isError && daily.text.contains("weekly"))
        #expect(!(try await call(world.server, "get_fitness_metrics", "{\(year)}")).isError)
    }

    @Test("every call is recorded, with free text and undeclared arguments redacted")
    func log() async throws {
        let world = try await makeWorld()
        _ = try await call(
            world.server, "list_activities",
            #"{"from":"2025-12-01","to":"2025-12-31","limit":5,"sport":"my knee hurts","secret":"x"}"#)
        _ = try await call(world.server, "get_activity", #"{"id":"\#(world.activityID)","streams":["speed"]}"#)
        let calls = await world.recorder.calls
        #expect(calls.map(\.tool) == ["list_activities", "get_activity"])
        #expect(calls[0].arguments == ["from": "2025-12-01", "to": "2025-12-31", "limit": "5", "sport": "…"])
        #expect(!calls[0].succeeded && calls[0].resultBytes == 0)
        #expect(calls[1].arguments == ["id": world.activityID.uuidString, "streams": "speed"])
        #expect(calls[1].succeeded && calls[1].resultBytes > 0)
    }

    @Test("the log keeps the newest calls across launches and can be cleared")
    func logFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "calls.json")
        let log = ToolCallLog(file: file, capacity: 2)
        for tool in ["a", "b", "c"] {
            await log.record(ToolCall(date: Self.today, tool: tool, arguments: [:], succeeded: true, resultBytes: 1))
        }
        #expect(await ToolCallLog(file: file).entries().map(\.tool) == ["c", "b"])
        await log.clear()
        #expect(await ToolCallLog(file: file).entries().isEmpty)
    }
}
