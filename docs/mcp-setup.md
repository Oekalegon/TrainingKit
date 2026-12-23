# Connecting the Training MCP server to Claude

How to use the training tools from Claude Code and Claude Desktop. The design is in
[`design/training-mcp-server.md`](design/training-mcp-server.md).

**What works today:** the demo server, `training-mcp-demo`, which serves the read tools over made-up data. It reads none of your
own training data. The real server is in the Mac app and is switched on in its Settings; see
[Later: the real server](#later-the-real-server).

## 1. Build and install

From the repository root:

```bash
swift build -c release --product training-mcp-demo
```

```bash
mkdir -p ~/.local/bin && install -m 755 .build/release/training-mcp-demo ~/.local/bin/
```

Register the installed copy, not the one in `.build`: a clean build or a removed worktree deletes that one and the connection
breaks. Run both commands again to update after the tools change, then restart the client.

## 2. Claude Code

```bash
claude mcp add --scope user --transport stdio training-demo -- "$HOME/.local/bin/training-mcp-demo"
```

`--scope user` makes it available in every project. Check it with:

```bash
claude mcp get training-demo
```

It should say `Connected`. New sessions have the tools; in a running terminal session use `/mcp` to reconnect.

## 3. Claude Desktop

In `~/Library/Application Support/Claude/claude_desktop_config.json`, add the server under `mcpServers`, next to any that are
there already. The path must be absolute: `~` and `$HOME` are not expanded.

```json
{
  "mcpServers": {
    "training-demo": {
      "command": "/Users/YOU/.local/bin/training-mcp-demo"
    }
  }
}
```

Quit Claude Desktop completely and open it again.

## 4. Try it

Ask, for example:

- "Using the training-demo tools, how did my load develop over the last eight weeks?"
- "Compare the last four weeks with the four before."
- "Explain how TSB is calculated."

The demo athlete runs four times a week, with a long run on Sundays, for the eight weeks up to yesterday. It has no planned
workouts, cycles or races, so those tools return empty lists. Every figure should come from a tool call.

Load figures are flagged as warming up (`isWarmingUp`): eight weeks is short for a fitness average over 42 days.

## Troubleshooting

| Symptom | Check |
|---|---|
| Claude Code says `Failed to connect` with `ENOENT` | The registered path does not exist. `claude mcp get training-demo` shows it; remove it with `claude mcp remove training-demo -s <scope>` and add it again. |
| Claude Code shows an old path | A `local` entry for one project overrides the `user` one. Remove the local entry from that project's folder. |
| Claude Desktop does not list the server | The config must be valid JSON; restart the app. Its log is `~/Library/Logs/Claude/mcp-server-training-demo.log`. |

## Later: the real server

The Mac app hosts the server (KIT-14). Claude starts `training-mcp-shim`, which forwards to the app on `127.0.0.1`, so the
app must be open.

1. Build and install it as above, with `training-mcp-shim` as the product.
2. In the Mac app, open **Training ▸ Settings** (⌘,), switch the server on and copy the token.
3. Register it, in Claude Code:

```bash
claude mcp add --scope user --transport stdio training --env TRAINING_MCP_TOKEN=YOUR_TOKEN -- "$HOME/.local/bin/training-mcp-shim"
```

Keep the server name before `--env`, which takes several values. The command, token included, stays in your shell history.

Or in Claude Desktop:

```json
{
  "mcpServers": {
    "training": {
      "command": "/Users/YOU/.local/bin/training-mcp-shim",
      "env": { "TRAINING_MCP_TOKEN": "<token from Settings>" }
    }
  }
}
```

`TRAINING_MCP_URL` overrides the endpoint (default `http://127.0.0.1:8765/mcp`; only loopback addresses are accepted).

The real server also drafts plans. Ask, for example, "draft next week's training" or "draft an eight-week block for my
race". Claude changes nothing: the draft waits in the Mac app, where a banner in the main window opens it for **Approve** or
**Discard**. It is dropped if you switch the server off or quit the app first.

The token is stored as plain text in the client's config file. Anyone who can read that file can read your training data while
the server is on; regenerate the token in Settings if it leaks. Remove the demo server once the real one works, so Claude
cannot mix made-up data with yours.
