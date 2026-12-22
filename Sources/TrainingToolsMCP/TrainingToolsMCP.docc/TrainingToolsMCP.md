# ``TrainingToolsMCP``

Serves TrainingKit's tool registry over the Model Context Protocol, so Claude Desktop and Claude Code can read the athlete's training data.

## Overview

``MCPServer`` answers JSON-RPC messages from a `ToolRegistry` and knows nothing about how they travel. ``StdioTransport`` carries them over standard input and output, one message per line. ``ForwardingServer`` is the logic of the small command Claude launches: it forwards each message to the server in the Mac app over HTTP, with the bearer token, and turns "the app is off" or "wrong token" into a message the model can relay.

The `training-mcp-demo` executable serves the read tools over a small made-up store, so the tools can be tried in Claude before the app hosts the real server. Add it to Claude Code with `claude mcp add --transport stdio training-demo -- /path/to/training-mcp-demo`, or to Claude Desktop under `mcpServers` in `claude_desktop_config.json`.

The `training-mcp-shim` executable reads `TRAINING_MCP_TOKEN` and `TRAINING_MCP_URL` (loopback only) and forwards to the app.

### What the server answers

The protocol version is 2025-06-18 and only the `tools` capability is offered. A tool that throws returns an `isError` result with a message the model can act on. Only protocol faults (bad JSON, an unknown method or tool) are JSON-RPC errors.

## Topics

### Serving tools

- ``MCPServer``
- ``StdioTransport``

### Forwarding to the app

- ``ForwardingServer``
