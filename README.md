# TrainingKit

A Swift package for iOS 17+, watchOS 10+, and macOS 14+: import completed training activities,
compute training load, plan structured workouts and training cycles, and project a continuous
fitness series (CTL/ATL/TSB/monotony/strain) with injury-risk and progress guardrails.

Libraries and two small command-line tools for Claude, no UI — companion iOS and Mac apps live in their own repositories and consume this
package as a remote Swift Package dependency.

## Package layout

| Target | Depends on | Platforms | Purpose |
|---|---|---|---|
| `TrainingCore` | Foundation only | all | Models, load calculators, series engine, estimators, store protocols |
| `TrainingHealthKit` | Core, HealthKit | iOS, watchOS, macOS 14+ | Activity + HR sample import, resting HR, biological sex |
| `TrainingWorkoutKit` | Core, WorkoutKit | iOS, watchOS | Structured workout ↔ `CustomWorkout`, schedule sync |
| `TrainingPersistence` | Core, SwiftData | all | SwiftData models + CloudKit sync, conforms to Core store protocols |
| `TrainingTools` | Core | all | Provider-neutral tool registry, JSON schemas, `PlanSandbox` |
| `TrainingToolsAnthropic` | Tools | all | Messages API tool-use loop |
| `TrainingToolsFoundationModels` | Tools, FoundationModels | iOS/macOS 26+ | On-device model adapter |
| `TrainingToolsMCP` | Tools | all | Model Context Protocol server, stdio transport and forwarding |
| `training-mcp-demo` (executable) | ToolsMCP, Tools, Core | macOS | The read tools over made-up data, to try in Claude |
| `training-mcp-shim` (executable) | ToolsMCP | macOS | Forwards Claude's messages to the server in the Mac app (not built yet) |

`TrainingFIT` (FIT/TCX import and export for Garmin/COROS) is planned for a later milestone.

See `docs/design/trainingKit-design.md` for the full MVP 1 design, including the fitness series
engine, plan evaluation guardrails, and periodisation model.

## Using it from Claude

[docs/mcp-setup.md](docs/mcp-setup.md) connects the MCP server to Claude Code and Claude Desktop.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for the branching strategy and CI requirements.
