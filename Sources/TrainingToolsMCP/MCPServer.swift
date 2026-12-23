import Foundation
import TrainingTools
import os

/// A Model Context Protocol server over a ``ToolRegistry``: it answers JSON-RPC messages and knows nothing about how they travel.
///
/// Transports (``StdioTransport``, and ``LocalMCPServer`` in the Mac app) feed it one message at a time through
/// ``handle(_:)``. It speaks protocol version `2025-06-18` and the `tools` capability only, with no resources, prompts or
/// notifications, so the list never changes while it runs.
///
/// Every result carries `dataAsOf` (``DataFreshness``, KIT-25): how current the data it was read from is.
///
/// A tool that throws is a *tool* error: the result has `isError: true` and the message, so the model can correct itself.
/// Only protocol faults (bad JSON, an unknown method or tool) are JSON-RPC errors.
public struct MCPServer: Sendable {
    /// The protocol version this server speaks.
    public static let protocolVersion = "2025-06-18"

    /// What the server calls itself in the handshake.
    public struct Info: Sendable, Equatable {
        public var name: String
        public var version: String
        /// Guidance for the model, sent once at the handshake.
        public var instructions: String?

        public init(name: String = "training", version: String = "0.1.0", instructions: String? = nil) {
            self.name = name
            self.version = version
            self.instructions = instructions
        }
    }

    /// The largest result of one tool call, in bytes of JSON (KIT-23). Every tool pages or bounds its own output; this
    /// holds when one doesn't.
    public static let defaultMaximumResultBytes = 64 * 1024

    private let registry: ToolRegistry
    private let maximumResultBytes: Int
    private let onCall: (@Sendable (ToolCall) async -> Void)?
    private let info: Info
    private let context: @Sendable () async throws -> ToolContext

    /// Creates a server.
    ///
    /// - Parameters:
    ///   - registry: The tools to serve.
    ///   - info: The name, version and instructions sent at the handshake.
    ///   - maximumResultBytes: The largest result sent; a larger one is replaced by an error asking to narrow the call.
    ///   - onCall: Told about every `tools/call` before it is answered, for example to keep a ``ToolCallLog``.
    ///   - context: Builds the context for one tool call. It is called per call, so `today` and the athlete stay current.
    public init(
        registry: ToolRegistry, info: Info = Info(), maximumResultBytes: Int = MCPServer.defaultMaximumResultBytes,
        onCall: (@Sendable (ToolCall) async -> Void)? = nil, context: @escaping @Sendable () async throws -> ToolContext
    ) {
        self.registry = registry
        self.info = info
        self.maximumResultBytes = maximumResultBytes
        self.onCall = onCall
        self.context = context
    }

    /// Handles one JSON-RPC message.
    ///
    /// - Parameter message: One complete message (no trailing newline).
    /// - Returns: The response, or `nil` for a notification, which has none.
    public func handle(_ message: Data) async -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: message) else {
            return Self.error(id: nil, code: -32700, message: "Parse error: the message is not JSON.")
        }
        guard let request = object as? [String: Any], request["jsonrpc"] as? String == "2.0" else {
            return Self.error(id: nil, code: -32600, message: "Invalid request: expected a JSON-RPC 2.0 object.")
        }
        let id = request["id"]
        guard let method = request["method"] as? String else {
            // A response to a request we never send: ignore it.
            return id == nil || request["result"] != nil || request["error"] != nil ? nil
                : Self.error(id: id, code: -32600, message: "Invalid request: no method.")
        }
        // A request without an id is a notification: never answered, even when it is unknown.
        let isNotification = id == nil
        if method == "initialize", isNotification { return nil }
        let params = request["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize": return Self.result(id: id, initialize(params))
        case "ping": return isNotification ? nil : Self.result(id: id, [:])
        case "tools/list": return isNotification ? nil : Self.result(id: id, ["tools": tools()])
        case "tools/call": return isNotification ? nil : await call(params, id: id)
        default:
            if isNotification { return nil }
            return Self.error(id: id, code: -32601, message: "Method not found: \(method).")
        }
    }

    private func initialize(_ params: [String: Any]) -> [String: Any] {
        var result: [String: Any] = [
            // A client that asks for another version is told ours and may disconnect, as the specification says.
            "protocolVersion": Self.protocolVersion,
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": ["name": info.name, "version": info.version],
        ]
        if let instructions = info.instructions { result["instructions"] = instructions }
        return result
    }

    private func tools() -> [[String: Any]] {
        registry.schemas().map { schema in
            var tool: [String: Any] = [
                "name": schema.name,
                "description": schema.description,
                "inputSchema": Self.json(schema.inputSchema),
                // Read-only tools say so, so a client need not ask before each call.
                "annotations": ["readOnlyHint": !schema.isMutating, "openWorldHint": false],
            ]
            tool["title"] = schema.name.replacingOccurrences(of: "_", with: " ").capitalized
            return tool
        }
    }

    private func call(_ params: [String: Any], id: Any?) async -> Data {
        guard let name = params["name"] as? String else {
            return Self.error(id: id, code: -32602, message: "Invalid params: tools/call needs a tool name.")
        }
        guard let schema = registry.schemas().first(where: { $0.name == name }) else {
            await record(name: "unknown", arguments: [:], succeeded: false, bytes: 0)
            return Self.error(id: id, code: -32602, message: "Unknown tool: \(name).")
        }
        let logged = ToolCall.redacted(params["arguments"] as? [String: Any] ?? [:], schema: schema.inputSchema)
        let outcome = await run(name, params: params)
        await record(name: name, arguments: logged, succeeded: !outcome.isError, bytes: outcome.isError ? 0 : outcome.text.utf8.count)
        return Self.result(id: id, ["content": [["type": "text", "text": outcome.text]], "isError": outcome.isError])
    }

    private func record(name: String, arguments: [String: String], succeeded: Bool, bytes: Int) async {
        Logger.tools.info("\(name, privacy: .public) \(arguments.description, privacy: .public) ok=\(succeeded) bytes=\(bytes)")
        await onCall?(ToolCall(date: Date(), tool: name, arguments: arguments, succeeded: succeeded, resultBytes: bytes))
    }

    /// Runs a known tool and gives the text to send, or what went wrong.
    private func run(_ name: String, params: [String: Any]) async -> (text: String, isError: Bool) {
        // `JSONSerialization` raises an Objective-C exception, which Swift cannot catch, for a top-level value that is not an object,
        // so anything else than an object (or none) is turned away here.
        let raw = params["arguments"]
        let arguments: [String: Any]
        if raw == nil || raw is NSNull {
            arguments = [:]
        } else if let object = raw as? [String: Any] {
            arguments = object
        } else {
            return ("The arguments of \(name) must be a JSON object.", true)
        }
        do {
            let argumentsJSON = try JSONSerialization.data(withJSONObject: arguments)
            let toolContext = try await context()
            let result = try await registry.dispatch(name: name, argumentsJSON: argumentsJSON, context: toolContext)
            let output = try Self.adding(await toolContext.dataFreshness(), to: result)
            guard output.count <= maximumResultBytes else {
                return ("The result is \(output.count) bytes, over the limit of \(maximumResultBytes). Ask for a shorter range, "
                    + "a smaller limit or fewer points.", true)
            }
            return (String(decoding: output, as: UTF8.self), false)
        } catch let error as ToolDispatchError {
            switch error {
            case .invalidArguments(_, let underlying):
                return ("Invalid arguments for \(name): \(Self.describe(underlying)). Check the tool's inputSchema.", true)
            case .invalidOutput:
                return ("The tool \(name) failed to encode its result. This is a bug in the server.", true)
            }
        } catch {
            return (Self.describe(error), true)
        }
    }

    // MARK: - JSON helpers

    /// `result` with `freshness` as its `dataAsOf` field. It is spliced in as bytes: reading the result back and writing
    /// it again would change how its numbers are written. A result that isn't an object is left as it is.
    private static func adding(_ freshness: DataFreshness, to result: Data) throws -> Data {
        guard result.first == UInt8(ascii: "{") else { return result }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var output = Data(#"{"dataAsOf":"#.utf8)
        output.append(try encoder.encode(freshness))
        let rest = result.dropFirst()
        if rest.first != UInt8(ascii: "}") { output.append(UInt8(ascii: ",")) }
        output.append(rest)
        return output
    }

    private static func describe(_ error: any Error) -> String {
        if let decoding = error as? DecodingError {
            switch decoding {
            case .keyNotFound(let key, _): return "missing '\(key.stringValue)'"
            case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
                let path = context.codingPath.map(\.stringValue).joined(separator: ".")
                return path.isEmpty ? context.debugDescription : "'\(path)': \(context.debugDescription)"
            @unknown default: return "the arguments could not be read"
            }
        }
        return (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }

    private static func json(_ schema: JSONSchema) -> Any {
        guard let data = try? JSONEncoder().encode(schema), let object = try? JSONSerialization.jsonObject(with: data) else { return [:] }
        return object
    }

    private static func result(id: Any?, _ result: [String: Any]) -> Data {
        encode(["jsonrpc": "2.0", "id": id ?? NSNull(), "result": result])
    }

    private static func error(id: Any?, code: Int, message: String) -> Data {
        encode(["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message]])
    }

    /// Compact JSON with no embedded newline, as the stdio framing requires.
    private static func encode(_ object: [String: Any]) -> Data {
        guard JSONSerialization.isValidJSONObject(object) else {
            return Data(#"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"Internal error: the response could not be written."}}"#.utf8)
        }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }
}
