import Foundation
import Network
import Testing
import TrainingCore
import TrainingTools
@testable import TrainingToolsMCP

private let token = "secret-token"

private func makeHandler() async throws -> MCPHTTPHandler {
    let store = InMemoryStore()
    let athlete = AthleteProfile(
        name: "Test", sex: .male, paceModel: PaceModel(thresholdPaceSecondsPerKilometer: 240),
        timeZone: TimeZone(identifier: "UTC")!, heartRateZoneHistory: [])
    try await store.save(athlete)
    let stores = StoreSet(
        activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store, athleteStore: store)
    let sandbox = try await PlanSandbox(snapshotOf: stores)
    let server = MCPServer(registry: .trainingReadTools()) {
        ToolContext(stores: stores, sandbox: sandbox, today: Date(timeIntervalSince1970: 1_766_232_000), athlete: athlete)
    }
    return MCPHTTPHandler(server: server, token: token)
}

private func head(
    method: String = "POST", path: String = "/mcp", _ changes: [String: String?] = [:]
) -> HTTPRequestHead {
    var headers = [
        "host": "127.0.0.1:8765", "authorization": "Bearer \(token)", "content-type": "application/json", "content-length": "2",
    ]
    for (name, value) in changes { headers[name] = value }
    return HTTPRequestHead(method: method, path: path, headers: headers)
}

@Suite("HTTP rules of the in-app server (KIT-14)")
struct MCPHTTPHandlerTests {
    @Test("a loopback request with the token is let through")
    func accepted() async throws {
        let handler = try await makeHandler()
        #expect(handler.refusal(for: head(), port: 8765) == nil)
        #expect(handler.refusal(for: head(["host": "LocalHost:8765", "content-type": "application/json; charset=utf-8"]), port: 8765) == nil)
    }

    @Test("a foreign or missing Host and any Origin are refused, token or not")
    func crossSite() async throws {
        let handler = try await makeHandler()
        for host in ["evil.example:8765", "127.0.0.1:1", "127.0.0.1", "127.0.0.1.evil.example:8765", nil] {
            #expect(handler.refusal(for: head(["host": host]), port: 8765)?.status == 403, "\(host ?? "no host")")
        }
        for origin in ["https://evil.example", "null", "http://127.0.0.1:8765"] {
            #expect(handler.refusal(for: head(["origin": origin]), port: 8765)?.status == 403, "\(origin)")
        }
    }

    @Test("a missing, wrong, shorter or longer token is refused")
    func tokens() async throws {
        let handler = try await makeHandler()
        for value in [nil, "", "Bearer", "Bearer ", "Basic \(token)", "Bearer wrong", "Bearer \(token.dropLast())", "Bearer \(token)x"] {
            #expect(handler.refusal(for: head(["authorization": value]), port: 8765)?.status == 401, "\(value ?? "none")")
        }
    }

    @Test("an empty server token accepts nothing")
    func emptyToken() async throws {
        let server = MCPServer(registry: .trainingReadTools()) { throw CancellationError() }
        let handler = MCPHTTPHandler(server: server, token: "")
        #expect(handler.refusal(for: head(["authorization": "Bearer "]), port: 8765)?.status == 401)
    }

    @Test("other paths, methods, types and lengths are refused")
    func shape() async throws {
        let handler = try await makeHandler()
        #expect(handler.refusal(for: head(path: "/"), port: 8765)?.status == 404)
        #expect(handler.refusal(for: head(method: "GET"), port: 8765)?.status == 405)
        #expect(handler.refusal(for: head(["content-type": "text/plain"]), port: 8765)?.status == 415)
        #expect(handler.refusal(for: head(["content-length": nil]), port: 8765)?.status == 411)
        #expect(handler.refusal(for: head(["content-length": "-1"]), port: 8765)?.status == 411)
        #expect(handler.refusal(for: head(["transfer-encoding": "chunked"]), port: 8765)?.status == 411)
        #expect(handler.refusal(for: head(["content-length": "1048577"]), port: 8765)?.status == 413)
        #expect(handler.refusal(for: head(["content-length": String(repeating: "9", count: 40)]), port: 8765)?.status == 413)
    }

    @Test("a repeated header or a line that is not HTTP does not parse")
    func parsing() {
        func parse(_ text: String) -> HTTPRequestHead? { HTTPRequestHead(parsing: Data(text.utf8)) }
        #expect(parse("POST /mcp HTTP/1.1\r\nHost: a\r\nX-Y:  b ")?.headers == ["host": "a", "x-y": "b"])
        #expect(parse("POST /mcp HTTP/1.1\r\nHost: a\r\nhost: b") == nil)
        #expect(parse("POST /mcp HTTP/1.1\r\nHost : a") == nil)
        #expect(parse("hello") == nil)
    }
}

@Suite("The in-app server over a real socket (KIT-14)", .serialized)
struct LocalMCPServerTests {
    private func url(_ port: UInt16) -> URL { URL(string: "http://127.0.0.1:\(port)/mcp")! }

    @Test("the shim's delivery reaches the tools, and a notification gets no answer")
    func roundTrip() async throws {
        let server = LocalMCPServer(handler: try await makeHandler(), port: 0)
        let port = try await server.start()
        let deliver = ForwardingServer.http(url: url(port), token: token, timeout: 10)
        let answer = try #require(try await deliver(Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)))
        #expect(String(decoding: answer, as: UTF8.self).contains("get_load_status"))
        #expect(try await deliver(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)) == nil)
        await server.stop()
    }

    @Test("a wrong token is told as refused, and a stopped server as not running")
    func refusals() async throws {
        let server = LocalMCPServer(handler: try await makeHandler(), port: 0)
        let port = try await server.start()
        let message = Data(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#.utf8)
        await #expect(throws: ForwardingServer.Refused.self) {
            _ = try await ForwardingServer.http(url: url(port), token: "wrong", timeout: 10)(message)
        }
        await server.stop()
        await #expect(throws: ForwardingServer.Unreachable.self) {
            _ = try await ForwardingServer.http(url: url(port), token: token, timeout: 10)(message)
        }
    }

    @Test("a large body arrives whole")
    func largeBody() async throws {
        let server = LocalMCPServer(handler: try await makeHandler(), port: 0)
        let port = try await server.start()
        let padding = String(repeating: "a", count: 500_000)
        let message = Data(#"{"jsonrpc":"2.0","id":7,"method":"ping","params":{"x":"\#(padding)"}}"#.utf8)
        let answer = try #require(try await ForwardingServer.http(url: url(port), token: token, timeout: 10)(message))
        #expect(String(decoding: answer, as: UTF8.self).contains(#""id":7"#))
        await server.stop()
    }

    @Test("a taken port is an error, and the server can start again after stopping")
    func ports() async throws {
        let first = LocalMCPServer(handler: try await makeHandler(), port: 0)
        let port = try await first.start()
        await #expect(throws: LocalMCPServer.StartError.self) { try await first.start() }
        let second = LocalMCPServer(handler: try await makeHandler(), port: port)
        await #expect(throws: LocalMCPServer.StartError.self) { try await second.start() }
        await first.stop()
        #expect(try await second.start() == port)
        await second.stop()
        // The port is free as soon as stop returns, over and over.
        for _ in 0..<10 {
            #expect(try await second.start() == port)
            await second.stop()
        }
    }

    @Test("a second stop waits for the port too")
    func overlappingStops() async throws {
        let server = LocalMCPServer(handler: try await makeHandler(), port: 0)
        let port = try await server.start()
        await server.stop()
        let running = LocalMCPServer(handler: try await makeHandler(), port: port)
        let next = LocalMCPServer(handler: try await makeHandler(), port: port)
        for _ in 0..<10 {
            #expect(try await running.start() == port)
            let first = Task { await running.stop() }
            while await running.currentListener != nil { await Task.yield() }
            await running.stop()
            #expect(try await next.start() == port)
            await next.stop()
            await first.value
        }
    }

    @Test("a client that never finishes its request is cut off")
    func slowClient() async throws {
        let server = LocalMCPServer(handler: try await makeHandler(), port: 0, requestTimeout: .milliseconds(200))
        let port = try await server.start()
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        connection.start(queue: .global())
        connection.send(content: Data("POST /mcp HTTP/1.1\r\n".utf8), completion: .idempotent)
        let started = Date()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 100) { _, _, _, _ in continuation.resume() }
        }
        #expect(Date().timeIntervalSince(started) < 5)
        connection.cancel()
        await server.stop()
    }

    @Test("what is not HTTP gets 400, and headers over the limit 431")
    func badHeads() async throws {
        let server = LocalMCPServer(handler: try await makeHandler(), port: 0)
        let port = try await server.start()
        let client = RawClient(port: port)
        client.send("hello\r\n\r\n")
        #expect(await client.readToEnd().hasPrefix("HTTP/1.1 400 "))
        let large = RawClient(port: port)
        large.send("POST /mcp HTTP/1.1\r\nX-Padding: \(String(repeating: "a", count: 20_000))\r\n\r\n")
        #expect(await large.readToEnd().hasPrefix("HTTP/1.1 431 "))
        await server.stop()
    }

    @Test("a client that asks before sending its body is told to go on")
    func expectContinue() async throws {
        let server = LocalMCPServer(handler: try await makeHandler(), port: 0)
        let port = try await server.start()
        let client = RawClient(port: port)
        let message = #"{"jsonrpc":"2.0","id":3,"method":"ping"}"#
        client.send(
            "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer \(token)\r\nContent-Type: application/json\r\n"
                + "Content-Length: \(message.utf8.count)\r\nExpect: 100-continue\r\n\r\n")
        #expect(await client.read()?.hasPrefix("HTTP/1.1 100 ") == true)
        client.send(message)
        let answer = await client.readToEnd()
        #expect(answer.hasPrefix("HTTP/1.1 200 ") && answer.contains(#""id":3"#))
        await server.stop()
    }

    @Test("a connection over the limit is closed at once, and stopping closes the others")
    func limitAndStop() async throws {
        let server = LocalMCPServer(
            handler: try await makeHandler(), port: 0, requestTimeout: .seconds(30), headTimeout: .seconds(30))
        let port = try await server.start()
        let idle = (0..<LocalMCPServer.maximumConnections).map { _ in RawClient(port: port) }
        try await Task.sleep(for: .milliseconds(500))
        let started = Date()
        #expect(await RawClient(port: port).readToEnd() == "")
        await server.stop()
        for client in idle { #expect(await client.readToEnd() == "") }
        #expect(Date().timeIntervalSince(started) < 10)
    }

    @Test("a silent client is cut off at the head deadline, well before the request's")
    func headDeadline() async throws {
        let server = LocalMCPServer(
            handler: try await makeHandler(), port: 0, requestTimeout: .seconds(30), headTimeout: .milliseconds(200))
        let port = try await server.start()
        let started = Date()
        #expect(await RawClient(port: port).readToEnd() == "")
        #expect(Date().timeIntervalSince(started) < 5)
        await server.stop()
    }

    @Test("cancelling a start leaves no listener behind")
    func cancelledStart() async throws {
        let server = LocalMCPServer(handler: try await makeHandler(), port: 0)
        let start = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await server.start()
        }
        await #expect(throws: LocalMCPServer.StartError.self) { try await start.value }
        #expect(await server.currentListener == nil)
        try await server.start()
        await server.stop()
    }

    @Test("a listener the system ends stops the server and says so once")
    func failedListener() async throws {
        let server = LocalMCPServer(handler: try await makeHandler(), port: 0)
        let port = try await server.start()
        let listener = try #require(await server.currentListener)
        let (failures, continuation) = AsyncStream.makeStream(of: String.self)
        let report: @Sendable (LocalMCPServer.StartError) -> Void = { continuation.yield($0.localizedDescription) }
        await server.listenerFailed(listener, port: port, reason: "gone", onFailure: report)
        await server.listenerFailed(listener, port: port, reason: "again", onFailure: report)
        continuation.finish()
        var said: [String] = []
        for await failure in failures { said.append(failure) }
        #expect(said == ["The server on port \(port) stopped: gone"])
        #expect(await server.currentListener == nil)
        try await server.start()
        await server.stop()
    }
}

/// A bare TCP client, for requests `URLSession` would not send.
private struct RawClient: Sendable {
    private let connection: NWConnection

    init(port: UInt16) {
        connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        connection.start(queue: .global())
    }

    func send(_ text: String) {
        connection.send(content: Data(text.utf8), completion: .idempotent)
    }

    /// The next bytes as text, or `nil` when the server closed.
    func read() async -> String? {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                continuation.resume(returning: data.flatMap { $0.isEmpty ? nil : String(decoding: $0, as: UTF8.self) })
            }
        }
    }

    /// Everything until the server closes.
    func readToEnd() async -> String {
        var text = ""
        while let more = await read() { text += more }
        return text
    }
}
