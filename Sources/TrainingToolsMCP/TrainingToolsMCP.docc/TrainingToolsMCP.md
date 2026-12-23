# ``TrainingToolsMCP``

Serves TrainingKit's tool registry over the Model Context Protocol, so Claude Desktop and Claude Code can read the athlete's training data.

## Overview

``MCPServer`` answers JSON-RPC messages from a `ToolRegistry` and knows nothing about how they travel. ``StdioTransport`` carries them over standard input and output, one message per line. ``LocalMCPServer`` is the HTTP listener the Mac app runs, on `127.0.0.1` only, and ``MCPHTTPHandler`` holds its rules on who may call. ``ForwardingServer`` is the logic of the small command Claude launches: it forwards each message to the server in the Mac app over HTTP, with the bearer token, and turns "the app is off" or "wrong token" into a message the model can relay.

The `training-mcp-demo` executable serves the read tools over a small made-up store, so the tools can be tried in Claude before the app hosts the real server. `docs/mcp-setup.md` in the repository says how to install it and connect Claude Code and Claude Desktop.

The `training-mcp-shim` executable reads `TRAINING_MCP_TOKEN` and `TRAINING_MCP_URL` (loopback only) and forwards to the app.

### Output size and the call log

A result over ``MCPServer/defaultMaximumResultBytes`` is replaced by an error that says to narrow the call. The server tells its owner about every `tools/call` as a ``ToolCall``, with free text redacted; the Mac app keeps them in a ``ToolCallLog`` the athlete can read. Which fields leave the process is listed in `docs/design/training-mcp-server.md`.

### What the server answers

The protocol version is 2025-06-18 and only the `tools` capability is offered. A tool that throws returns an `isError` result with a message the model can act on. Only protocol faults (bad JSON, an unknown method or tool) are JSON-RPC errors.

## Topics

### Serving tools

- ``MCPServer``
- ``StdioTransport``

### Seeing what was asked

- ``ToolCall``
- ``ToolCallLog``

### The server in the Mac app

- ``LocalMCPServer``
- ``MCPHTTPHandler``
- ``HTTPRequestHead``
- ``HTTPResponse``

### Forwarding to the app

- ``ForwardingServer``
