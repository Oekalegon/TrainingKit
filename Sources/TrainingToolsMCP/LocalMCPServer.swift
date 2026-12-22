#if canImport(Network) && !os(watchOS)
import Foundation
import Network

/// The HTTP listener of the in-app server (KIT-14): bound to `127.0.0.1` only, one request per connection, each judged by an
/// ``MCPHTTPHandler``.
///
/// A sandboxed app needs the `com.apple.security.network.server` entitlement to start it.
public actor LocalMCPServer {
    /// The port the shim looks for unless told otherwise.
    public static let defaultPort: UInt16 = 8765

    /// Why the listener could not start.
    public enum StartError: Error, LocalizedError {
        /// ``LocalMCPServer/start(onFailure:)`` was called on a server that is already listening.
        case alreadyRunning
        /// The system would not open the port, for example because something else has it.
        case cannotListen(port: UInt16, reason: String)
        /// The listener was running and the system ended it.
        case stoppedListening(port: UInt16, reason: String)

        public var errorDescription: String? {
            switch self {
            case .alreadyRunning: "The server is already running."
            case .cannotListen(let port, let reason): "Port \(port) on this Mac could not be opened: \(reason)"
            case .stoppedListening(let port, let reason): "The server on port \(port) stopped: \(reason)"
            }
        }
    }

    private static let maximumHeadBytes = 16_384
    static let maximumConnections = 16

    private let handler: MCPHTTPHandler
    private let requestedPort: UInt16
    private let requestTimeout: Duration
    private let headTimeout: Duration
    private let queue = DispatchQueue(label: "training.mcp.server")
    private var listener: NWListener?
    /// Follows the listener's states once it is ready; it ends when the listener is cancelled. Kept after closing, so that
    /// every ``stop()`` can wait for it.
    private var watcher: Task<Void, Never>?
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    /// Creates a server that is not listening yet.
    ///
    /// - Parameters:
    ///   - handler: Judges and answers the requests.
    ///   - port: The port on `127.0.0.1`; 0 lets the system pick one.
    ///   - requestTimeout: How long a client has to send its body, and afterwards to read the answer and close.
    ///   - headTimeout: How long a client has to send its headers, which carry the token; never longer than `requestTimeout`.
    ///     It is short so that connections which never show a token do not hold the few slots for long.
    public init(
        handler: MCPHTTPHandler, port: UInt16 = LocalMCPServer.defaultPort, requestTimeout: Duration = .seconds(10),
        headTimeout: Duration = .seconds(2)
    ) {
        self.handler = handler
        self.requestedPort = port
        self.requestTimeout = requestTimeout
        self.headTimeout = min(headTimeout, requestTimeout)
    }

    /// Starts listening.
    ///
    /// Cancelling the calling task before the port is open closes it again.
    ///
    /// - Parameter onFailure: Called once if the system ends the listener after it started; the server is then stopped. It is not
    ///   called for ``stop()``.
    /// - Returns: The port listened on.
    /// - Throws: ``StartError``.
    @discardableResult
    public func start(onFailure: (@Sendable (StartError) -> Void)? = nil) async throws -> UInt16 {
        guard listener == nil else { throw StartError.alreadyRunning }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: requestedPort) ?? .any)
        parameters.allowLocalEndpointReuse = true
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw StartError.cannotListen(port: requestedPort, reason: error.localizedDescription)
        }
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            Task { await self?.accept(connection) }
        }
        let (states, continuation) = AsyncStream.makeStream(of: NWListener.State.self)
        listener.stateUpdateHandler = { continuation.yield($0) }
        listener.start(queue: queue)
        var reason = "stopped while starting"
        starting: for await state in states {
            switch state {
            case .ready:
                guard self.listener === listener, let port = listener.port?.rawValue else { break starting }
                watch(states, of: listener, port: port, onFailure: onFailure)
                return port
            case .failed(let error), .waiting(let error):
                reason = error.localizedDescription
                break starting
            case .cancelled:
                break starting
            default: continue
            }
        }
        // Also reached when the calling task is cancelled, which ends the states. Only this call's listener is closed: another
        // may have been started meanwhile.
        listener.cancel()
        if self.listener === listener { close() }
        throw StartError.cannotListen(port: requestedPort, reason: reason)
    }

    /// The listener while there is one; the tests fail it by hand.
    var currentListener: NWListener? { listener }

    /// Stops the server because the system ended `failed`, unless that listener was already replaced or stopped.
    func listenerFailed(_ failed: NWListener, port: UInt16, reason: String, onFailure: (@Sendable (StartError) -> Void)?) {
        guard listener === failed else { return }
        close()
        onFailure?(.stoppedListening(port: port, reason: reason))
    }

    private func watch(
        _ states: AsyncStream<NWListener.State>, of listener: NWListener, port: UInt16,
        onFailure: (@Sendable (StartError) -> Void)?
    ) {
        watcher = Task { [weak self] in
            for await state in states {
                switch state {
                case .failed(let error):
                    await self?.listenerFailed(listener, port: port, reason: error.localizedDescription, onFailure: onFailure)
                    return
                case .cancelled: return
                default: continue
                }
            }
        }
    }

    /// Stops listening and drops the open connections. Safe to call when not running.
    ///
    /// For a server that was listening, returns once the port is free, so that one can be started on it straight away. A
    /// start that failed or was cancelled is not waited for.
    public func stop() async {
        close()
        await watcher?.value
    }

    private func close() {
        listener?.cancel()
        listener = nil
        for connection in connections.values { connection.cancel() }
        connections = [:]
    }

    private func accept(_ connection: NWConnection) {
        guard let port = listener?.port?.rawValue, connections.count < Self.maximumConnections else {
            connection.cancel()
            return
        }
        connections[ObjectIdentifier(connection)] = connection
        connection.start(queue: queue)
        Task {
            await serve(connection, port: port)
            connection.cancel()
            connections[ObjectIdentifier(connection)] = nil
        }
    }

    private func serve(_ connection: NWConnection, port: UInt16) async {
        // A client that sends nothing, or never finishes, is cut off: cancelling ends the pending receive.
        let headDeadline = cancellation(of: connection, after: headTimeout)
        defer { headDeadline.cancel() }
        guard let request = await readHead(connection) else { return }
        headDeadline.cancel()
        let response: HTTPResponse
        switch request {
        case .refused(let refusal): response = refusal
        case .parsed(let head, let start):
            if let refusal = handler.refusal(for: head, port: port) {
                response = refusal
            } else {
                let bodyDeadline = cancellation(of: connection, after: requestTimeout)
                defer { bodyDeadline.cancel() }
                guard let body = await readBody(connection, head: head, start: start) else { return }
                // The tools may take as long as they need.
                bodyDeadline.cancel()
                response = await handler.response(to: body)
            }
        }
        let closing = cancellation(of: connection, after: requestTimeout)
        defer { closing.cancel() }
        await send(response.serialized, on: connection, closing: true)
        // Closing with unread bytes resets the connection, which can lose the answer, so what is left is read and dropped.
        while await receive(connection) != nil {}
    }

    private func cancellation(of connection: NWConnection, after timeout: Duration) -> Task<Void, Never> {
        Task {
            try? await Task.sleep(for: timeout)
            if !Task.isCancelled { connection.cancel() }
        }
    }

    private enum Head {
        /// The head, and whatever of the body came with it.
        case parsed(HTTPRequestHead, start: Data)
        case refused(HTTPResponse)
    }

    /// Reads up to the end of the headers; `nil` when the client went away first.
    private func readHead(_ connection: NWConnection) async -> Head? {
        var buffer = Data()
        let end = Data("\r\n\r\n".utf8)
        while buffer.range(of: end) == nil {
            guard buffer.count <= Self.maximumHeadBytes else { return .refused(.refusal(431, "The headers are too large.")) }
            guard let chunk = await receive(connection) else { return nil }
            buffer.append(chunk)
        }
        guard let separator = buffer.range(of: end), separator.lowerBound <= Self.maximumHeadBytes else {
            return .refused(.refusal(431, "The headers are too large."))
        }
        guard let head = HTTPRequestHead(parsing: buffer[buffer.startIndex..<separator.lowerBound]) else {
            return .refused(.refusal(400, "Not an HTTP request."))
        }
        return .parsed(head, start: Data(buffer[separator.upperBound...]))
    }

    /// Reads the rest of an accepted request's body; `nil` when the client went away first.
    private func readBody(_ connection: NWConnection, head: HTTPRequestHead, start: Data) async -> Data? {
        let length = head.headers["content-length"].flatMap(Int.init) ?? 0
        var body = start
        if body.count < length, head.headers["expect"]?.lowercased() == "100-continue" {
            await send(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), on: connection, closing: false)
        }
        while body.count < length {
            guard let chunk = await receive(connection) else { return nil }
            body.append(chunk)
        }
        return Data(body.prefix(length))
    }

    /// The next bytes, or `nil` when there are no more.
    private nonisolated func receive(_ connection: NWConnection) async -> Data? {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                continuation.resume(returning: data?.isEmpty == false ? data : nil)
            }
        }
    }

    private nonisolated func send(_ data: Data, on connection: NWConnection, closing: Bool) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            connection.send(
                content: data, contentContext: closing ? .finalMessage : .defaultMessage, isComplete: true,
                completion: .contentProcessed { _ in continuation.resume() })
        }
    }
}
#endif
