import Foundation

/// The request line and headers of one HTTP request, as ``MCPHTTPHandler`` judges them before the body is read.
public struct HTTPRequestHead: Sendable, Equatable {
    public var method: String
    public var path: String
    /// Header values by lowercased name.
    public var headers: [String: String]

    public init(method: String, path: String, headers: [String: String]) {
        self.method = method
        self.path = path
        self.headers = headers
    }

    /// Parses the bytes up to, not including, the empty line that ends the head.
    ///
    /// - Returns: `nil` when this is not an HTTP/1.x request, or a header is repeated: two `Host`, `Authorization` or
    ///   `Content-Length` lines would let two readers of one request disagree.
    public init?(parsing data: Data) {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        var lines = text.components(separatedBy: "\r\n")
        let request = lines.removeFirst().split(separator: " ")
        guard request.count == 3, request[2].hasPrefix("HTTP/1.") else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let name = line[..<colon].lowercased()
            // Space before the colon or a folded line is not allowed (RFC 9112).
            guard !name.isEmpty, !name.contains(" "), !name.contains("\t"), headers[name] == nil else { return nil }
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        self.init(method: String(request[0]), path: String(request[1]), headers: headers)
    }
}

/// One HTTP response with a whole body; the connection closes after it.
public struct HTTPResponse: Sendable, Equatable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    /// An error with a line of plain text saying what was wrong.
    static func refusal(_ status: Int, _ reason: String, headers: [String: String] = [:]) -> HTTPResponse {
        var headers = headers
        headers["Content-Type"] = "text/plain; charset=utf-8"
        return HTTPResponse(status: status, headers: headers, body: Data((reason + "\n").utf8))
    }

    /// The bytes to send.
    var serialized: Data {
        var all = headers
        all["Content-Length"] = String(body.count)
        all["Connection"] = "close"
        let phrase = [
            200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
            405: "Method Not Allowed", 411: "Length Required", 413: "Content Too Large", 415: "Unsupported Media Type",
            431: "Request Header Fields Too Large",
        ][status] ?? "Error"
        let head = "HTTP/1.1 \(status) \(phrase)\r\n" + all.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)\r\n" }.joined()
        return Data((head + "\r\n").utf8) + body
    }
}
