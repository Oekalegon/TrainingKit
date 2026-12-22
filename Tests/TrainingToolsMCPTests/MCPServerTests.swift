import Foundation
import Testing
import TrainingCore
import TrainingTools
@testable import TrainingToolsMCP

@Suite("MCP server (KIT-16)")
struct MCPServerTests {
    private func server() async throws -> MCPServer {
        let store = InMemoryStore()
        let athlete = AthleteProfile(
            name: "Test", sex: .male, paceModel: PaceModel(thresholdPaceSecondsPerKilometer: 240),
            timeZone: TimeZone(identifier: "UTC")!,
            heartRateZoneHistory: [
                HeartRateZoneSettings(
                    effectiveDate: .distantPast, restingHeartRateBPM: 50, maxHeartRateBPM: 190, lactateThresholdHeartRateBPM: nil,
                    zoneMethod: .karvonen)
            ])
        try await store.save(athlete)
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store, athleteStore: store)
        let sandbox = try await PlanSandbox(snapshotOf: stores)
        return MCPServer(registry: .trainingReadTools(), info: .init(instructions: "Use the tools.")) {
            ToolContext(stores: stores, sandbox: sandbox, today: Date(timeIntervalSince1970: 1_766_232_000), athlete: athlete)
        }
    }

    private func send(_ server: MCPServer, _ json: String) async throws -> [String: Any]? {
        guard let data = await server.handle(Data(json.utf8)) else { return nil }
        #expect(!String(decoding: data, as: UTF8.self).contains("\n"))
        return try JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    @Test("initialize answers with the protocol version, the tools capability and the instructions")
    func initialize() async throws {
        let reply = try #require(try await send(try await server(), """
            {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"x","version":"1"}}}
            """))
        let result = try #require(reply["result"] as? [String: Any])
        #expect(reply["id"] as? Int == 1 && result["protocolVersion"] as? String == "2025-06-18")
        #expect((result["capabilities"] as? [String: Any])?["tools"] != nil && result["instructions"] as? String == "Use the tools.")
    }

    @Test("notifications get no answer, even an unknown one")
    func notifications() async throws {
        let server = try await server()
        #expect(try await send(server, #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        #expect(try await send(server, #"{"jsonrpc":"2.0","method":"notifications/whatever"}"#) == nil)
    }

    @Test("tools/list has every registered tool with a schema, a description and a read-only hint")
    func list() async throws {
        let reply = try #require(try await send(try await server(), #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#))
        let tools = try #require((reply["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        #expect(tools.count == ToolRegistry.trainingReadTools().schemas().count)
        let activity = try #require(tools.first { $0["name"] as? String == "get_activity" })
        let schema = try #require(activity["inputSchema"] as? [String: Any])
        #expect(schema["type"] as? String == "object" && (schema["required"] as? [String]) == ["id"])
        #expect((activity["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool == true)
        #expect((activity["description"] as? String)?.isEmpty == false)
    }

    @Test("a tool call returns the tool's JSON as text, and a tool that throws is an isError result, not a protocol error")
    func call() async throws {
        let server = try await server()
        let ok = try #require(try await send(server, """
            {"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_athlete_profile","arguments":{}}}
            """))
        let result = try #require(ok["result"] as? [String: Any])
        #expect(result["isError"] as? Bool == false)
        let text = try #require(((result["content"] as? [[String: Any]])?.first)?["text"] as? String)
        #expect(try JSONSerialization.jsonObject(with: Data(text.utf8)) is [String: Any])
        let failed = try #require(try await send(server, """
            {"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"get_activity","arguments":{"id":"nope"}}}
            """))
        let failure = try #require(failed["result"] as? [String: Any])
        #expect(failure["isError"] as? Bool == true && failed["error"] == nil)
        #expect((((failure["content"] as? [[String: Any]])?.first)?["text"] as? String)?.contains("list_activities") == true)
    }

    @Test("bad arguments are a correctable tool error that names what is wrong")
    func badArguments() async throws {
        let reply = try #require(try await send(try await server(), """
            {"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"get_activity","arguments":{}}}
            """))
        let result = try #require(reply["result"] as? [String: Any])
        let text = try #require(((result["content"] as? [[String: Any]])?.first)?["text"] as? String)
        #expect(result["isError"] as? Bool == true && text.contains("missing 'id'"))
    }

    @Test("protocol faults are JSON-RPC errors with the standard codes")
    func faults() async throws {
        let server = try await server()
        func code(_ json: String) async throws -> Int? {
            ((try await send(server, json))?["error"] as? [String: Any])?["code"] as? Int
        }
        #expect(try await code("not json") == -32700)
        #expect(try await code(#"{"id":1,"method":"ping"}"#) == -32600)
        #expect(try await code(#"{"jsonrpc":"2.0","id":1,"method":"nope"}"#) == -32601)
        #expect(try await code(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"nope"}}"#) == -32602)
        #expect(try await code(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{}}"#) == -32602)
        let ping = try #require(try await send(server, #"{"jsonrpc":"2.0","id":"abc","method":"ping"}"#))
        #expect(ping["id"] as? String == "abc" && ping["result"] != nil)
    }

    @Test("the stdio transport answers each line in order and writes nothing else")
    func stdio() async throws {
        let server = try await server()
        let input = Pipe(), output = Pipe()
        let lines = [
            #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#, #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, "",
            #"{"jsonrpc":"2.0","id":2,"method":"ping"}"#,
        ].joined(separator: "\n") + "\n"
        input.fileHandleForWriting.write(Data(lines.utf8))
        try input.fileHandleForWriting.close()
        await StdioTransport.run(server, input: input.fileHandleForReading, output: output.fileHandleForWriting)
        try output.fileHandleForWriting.close()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let replies = text.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        #expect(replies.compactMap { $0["id"] as? Int } == [1, 2])
    }
}

@Suite("Forwarding shim (KIT-22)")
struct ForwardingServerTests {
    private func reply(_ shim: ForwardingServer, _ json: String) async throws -> [String: Any]? {
        guard let data = await shim.handle(Data(json.utf8)) else { return nil }
        return try JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    @Test("answers from the app pass through untouched, and a notification stays unanswered")
    func passThrough() async throws {
        let shim = ForwardingServer { message in
            (try JSONSerialization.jsonObject(with: message) as? [String: Any])?["id"] == nil ? nil : Data(#"{"jsonrpc":"2.0","id":1,"result":{}}"#.utf8)
        }
        #expect(try await reply(shim, #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#)?["result"] != nil)
        #expect(try await reply(shim, #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
    }

    @Test("with the app off, a tool call gets a readable tool error and other requests a JSON-RPC error")
    func appOff() async throws {
        let shim = ForwardingServer { _ in throw ForwardingServer.Unreachable() }
        let call = try #require(try await reply(shim, #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"x"}}"#))
        let result = try #require(call["result"] as? [String: Any])
        let text = try #require(((result["content"] as? [[String: Any]])?.first)?["text"] as? String)
        #expect(call["id"] as? Int == 7 && result["isError"] as? Bool == true && text.contains("switch the server on in Preferences"))
        let list = try #require(try await reply(shim, #"{"jsonrpc":"2.0","id":8,"method":"tools/list"}"#))
        #expect((list["error"] as? [String: Any])?["code"] as? Int == -32000)
        #expect(try await reply(shim, #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
    }

    @Test("a refused token says so and tells the user where to find it")
    func refused() async throws {
        let shim = ForwardingServer { _ in throw ForwardingServer.Refused(reason: "the token was not accepted") }
        let reply = try #require(try await reply(shim, #"{"jsonrpc":"2.0","id":1,"method":"initialize"}"#))
        let message = try #require((reply["error"] as? [String: Any])?["message"] as? String)
        #expect(message.contains("token was not accepted") && message.contains("Preferences"))
    }
}
