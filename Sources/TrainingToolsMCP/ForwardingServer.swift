import Foundation

/// The other half of the stdio story (KIT-22): the command Claude launches forwards each message to the server in the Mac app
/// and gives back what it answers, with a plain message when the app is not there.
///
/// It does not understand the protocol beyond reading each message's `id` and `method`, so the app's server can grow tools without
/// the shim changing.
public struct ForwardingServer: Sendable {
    /// Delivers one message to the app and returns its answer, or `nil` when the app sent none (a notification).
    public typealias Delivery = @Sendable (Data) async throws -> Data?

    private let deliver: Delivery

    /// Creates a forwarder.
    ///
    /// - Parameter deliver: Sends a message to the app. It throws ``Unreachable`` when nothing is listening and ``Refused`` for a bad
    ///   token or a switched-off server.
    public init(deliver: @escaping Delivery) { self.deliver = deliver }

    /// The app's server is not running: it is closed, or switched off in Preferences.
    public struct Unreachable: Error, Sendable {
        public init() {}
    }

    /// The server did not answer in time. The call may still have run.
    public struct TimedOut: Error, Sendable {
        public let seconds: Int
        public init(seconds: Int) { self.seconds = seconds }
    }

    /// The server answered but would not take the message, for example with a wrong token.
    public struct Refused: Error, Sendable {
        public let reason: String
        public init(reason: String) { self.reason = reason }
    }

    /// Handles one message from the client.
    ///
    /// - Returns: What to write back, or `nil` for a notification.
    public func handle(_ message: Data) async -> Data? {
        do {
            return try await deliver(message)
        } catch {
            return Self.failure(for: message, error: error)
        }
    }

    static func failure(for message: Data, error: any Error) -> Data? {
        guard let request = (try? JSONSerialization.jsonObject(with: message)) as? [String: Any], let id = request["id"] else { return nil }
        let text: String
        switch error {
        case is Unreachable:
            text = "The Training server is not running. Open the Training app on the Mac and switch the server on in Preferences."
        case let timeout as TimedOut:
            text = "The Training server did not answer within \(timeout.seconds) seconds. The call may still have run; try a smaller range."
        case let refused as Refused:
            text = "The Training server refused the request: \(refused.reason). Copy the token again from Preferences."
        default:
            text = "The Training server could not be reached: \(error.localizedDescription)"
        }
        // A tool call gets a result the model can read and relay; anything else a JSON-RPC error.
        let object: [String: Any] =
            request["method"] as? String == "tools/call"
            ? ["jsonrpc": "2.0", "id": id, "result": ["content": [["type": "text", "text": text]], "isError": true]]
            : ["jsonrpc": "2.0", "id": id, "error": ["code": -32000, "message": text]]
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// Delivery over HTTP: POST each message to `url` with the bearer token, as the Streamable HTTP transport does.
    ///
    /// This is narrower than the whole Streamable HTTP transport, on purpose: it sends `Accept: application/json`, keeps no session
    /// and reads one JSON response per message. That works because the app's server (KIT-14) is ours and always answers a single JSON
    /// body with no event stream and no session id. A third-party server that streams would not work through it.
    ///
    /// - Parameters:
    ///   - url: The server's MCP endpoint on `127.0.0.1`.
    ///   - token: The bearer token from the app's Preferences.
    ///   - session: The URL session to use; the tests pass one with a stubbed protocol.
    ///   - timeout: Seconds to wait for an answer.
    public static func http(url: URL, token: String, session: URLSession = .shared, timeout: Int = 120) -> Delivery {
        { message in
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.httpBody = message
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.timeoutInterval = TimeInterval(timeout)
            let data: Data, response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch let error as URLError where error.code == .timedOut {
                throw TimedOut(seconds: timeout)
            } catch let error as URLError where [.cannotConnectToHost, .networkConnectionLost, .cannotFindHost].contains(error.code) {
                throw Unreachable()
            }
            guard let status = (response as? HTTPURLResponse)?.statusCode else { throw Unreachable() }
            switch status {
            case 200: return data.isEmpty ? nil : data
            case 202, 204: return nil
            case 401, 403: throw Refused(reason: "the token was not accepted")
            case 404, 503: throw Unreachable()
            default: throw Refused(reason: "HTTP \(status)")
            }
        }
    }
}
