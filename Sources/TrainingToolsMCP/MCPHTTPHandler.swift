import Foundation

/// The rules of the in-app HTTP server (KIT-14): who may call it and what is answered. It knows nothing about sockets, which are
/// ``LocalMCPServer``'s.
///
/// Any web page the athlete visits can send requests to `127.0.0.1`, and what is served is health data, so a request must:
///
/// - name the loopback address and this port in `Host`, which a page reaching the server through its own domain (DNS
///   rebinding) does not;
/// - carry no `Origin`: browsers send one, the clients served here do not;
/// - carry the bearer token.
///
/// These are checked on the head, before a body is read.
public struct MCPHTTPHandler: Sendable {
    /// The path of the MCP endpoint.
    public static let path = "/mcp"
    /// The largest request body accepted. Tool calls are small.
    public static let maximumBodyBytes = 1_048_576

    private let server: MCPServer
    private let token: [UInt8]

    /// Creates a handler.
    ///
    /// - Parameters:
    ///   - server: Answers the messages of accepted requests.
    ///   - token: The bearer token every request must carry. An empty token accepts no request.
    public init(server: MCPServer, token: String) {
        self.server = server
        self.token = Array(token.utf8)
    }

    /// Judges a request by its head.
    ///
    /// - Parameters:
    ///   - head: The request line and headers.
    ///   - port: The port the server listens on.
    /// - Returns: The refusal to send, or `nil` to go on and read the body.
    public func refusal(for head: HTTPRequestHead, port: UInt16) -> HTTPResponse? {
        let host = head.headers["host"]?.lowercased()
        guard host == "127.0.0.1:\(port)" || host == "localhost:\(port)" else {
            return .refusal(403, "The Host header must be the loopback address and port of this server.")
        }
        guard head.headers["origin"] == nil else {
            return .refusal(403, "Requests from a browser are not accepted.")
        }
        guard authorized(head.headers["authorization"]) else {
            return .refusal(401, "Missing or wrong bearer token.", headers: ["WWW-Authenticate": "Bearer"])
        }
        guard head.path == Self.path else { return .refusal(404, "Not found.") }
        // No event stream and no session, so there is nothing to GET or DELETE.
        guard head.method == "POST" else { return .refusal(405, "Only POST is supported.", headers: ["Allow": "POST"]) }
        let type = head.headers["content-type"]?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased()
        guard type == "application/json" else { return .refusal(415, "The body must be application/json.") }
        guard head.headers["transfer-encoding"] == nil, let length = head.headers["content-length"], !length.isEmpty,
            length.allSatisfy({ $0.isASCII && $0.isNumber })
        else { return .refusal(411, "A Content-Length is required.") }
        guard let bytes = Int(length), bytes <= Self.maximumBodyBytes else { return .refusal(413, "The request is too large.") }
        return nil
    }

    /// Answers the body of a request ``refusal(for:port:)`` let through: the message's answer as one JSON body, or `202` for a
    /// notification, which has none.
    public func response(to body: Data) async -> HTTPResponse {
        guard let answer = await server.handle(body) else { return HTTPResponse(status: 202) }
        return HTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: answer)
    }

    private func authorized(_ header: String?) -> Bool {
        guard !token.isEmpty, let header, header.lowercased().hasPrefix("bearer ") else { return false }
        let given = Array(header.dropFirst(7).utf8)
        // Looks at every byte whether or not one differed, so the time taken does not tell how much of a guess was right.
        var difference = given.count ^ token.count
        for index in token.indices { difference |= Int(token[index] ^ (index < given.count ? given[index] : 0)) }
        return difference == 0
    }
}
