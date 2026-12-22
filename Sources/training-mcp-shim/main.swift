import Foundation
import TrainingToolsMCP

// The command Claude Desktop and Claude Code launch (KIT-22). It forwards every message from standard input to the Training server
// in the Mac app and writes the answers to standard output.
//
//   TRAINING_MCP_TOKEN  the bearer token from the app's Preferences (required)
//   TRAINING_MCP_URL    the server's endpoint (default http://127.0.0.1:8765/mcp)

let environment = ProcessInfo.processInfo.environment
guard let token = environment["TRAINING_MCP_TOKEN"], !token.isEmpty else {
    FileHandle.standardError.write(Data("training-mcp-shim: set TRAINING_MCP_TOKEN to the token shown in the Training app's Preferences.\n".utf8))
    exit(2)
}
guard let url = URL(string: environment["TRAINING_MCP_URL"] ?? "http://127.0.0.1:8765/mcp"),
    ["127.0.0.1", "localhost", "::1"].contains(url.host ?? "")
else {
    FileHandle.standardError.write(Data("training-mcp-shim: TRAINING_MCP_URL must point at 127.0.0.1.\n".utf8))
    exit(2)
}
let forwarder = ForwardingServer(deliver: ForwardingServer.http(url: url, token: token))
await StdioTransport.run { await forwarder.handle($0) }
