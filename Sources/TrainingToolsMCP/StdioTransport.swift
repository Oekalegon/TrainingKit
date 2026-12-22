import Foundation

/// Runs an ``MCPServer`` over standard input and output: one JSON message per line each way.
///
/// Nothing but protocol messages is written to standard output, because a client reads every line there as a message. Logs go to
/// standard error, which Claude Desktop and Claude Code keep in their MCP logs.
public enum StdioTransport {
    /// Reads lines from `input` until it closes, answers each, and returns.
    ///
    /// Messages are handled one at a time in order, which is all a single client needs.
    ///
    /// - Parameters:
    ///   - server: The server that answers.
    ///   - input: Where requests come from, standard input by default.
    ///   - output: Where responses go, standard output by default.
    public static func run(
        _ server: MCPServer, input: FileHandle = .standardInput, output: FileHandle = .standardOutput
    ) async {
        await run(input: input, output: output) { await server.handle($0) }
    }

    /// Reads lines from `input` until it closes, answers each with `respond`, and returns.
    ///
    /// - Parameters:
    ///   - input: Where requests come from.
    ///   - output: Where responses go.
    ///   - respond: Turns one message into its answer, or `nil` for none.
    public static func run(
        input: FileHandle = .standardInput, output: FileHandle = .standardOutput, respond: @Sendable (Data) async -> Data?
    ) async {
        do {
            for try await line in input.bytes.lines {
                guard !line.isEmpty else { continue }
                if let response = await respond(Data(line.utf8)) {
                    try output.write(contentsOf: response + Data("\n".utf8))
                }
            }
        } catch {
            FileHandle.standardError.write(Data("training-mcp: stopped: \(error)\n".utf8))
        }
    }
}
