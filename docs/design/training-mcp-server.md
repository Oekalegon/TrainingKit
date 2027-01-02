# Training MCP server (KIT-12, scoped in KIT-13)

An MCP server that lets an assistant such as Claude read the athlete's training data and propose plan changes, for
**analysing past training and planning the next block** (alongside the Run Elite / triphasic skill, `triphasic-design.md`).
It exposes the `TrainingTools` registry of [`trainingKit-design.md` §11](trainingKit-design.md#11-llm-tool-layer-trainingtools-mvp-3)
over MCP, so the AI Coach and the MCP server share one tool set. Decisions of 2026-12-20; the tickets are KIT-12 to KIT-25.

## 1. Decisions

| Question | Decision |
|---|---|
| Where it runs | Inside the Mac app, as a local server on `127.0.0.1`. A small stdio shim lets Claude Desktop and Claude Code launch a connection to it. It works only while the app runs. |
| Switch | A switch in the Mac app's Settings turns it on and off. **Off by default.** Off stops the listener and drops connections. |
| First uses | Analysing past training; planning the next block. |
| Writes | Plan changes only into a sandbox (§5), never into the stores: the user reviews the diff and approves it in the app, and `commit_sandbox` is not a tool. The exceptions are races (KIT-26, decided 2026-12-23): `add_race` and `update_race` save at once, and courses (KIT-42, decided 2027-01-02): `rename_course`, `cut_course`, `create_course_from_activity` and `set_template_course` save at once. No tool deletes. |
| Who sees the data | Claude only, through the athlete's own clients. No local-model requirement. |
| Numbers | Computed by deterministic tools in `TrainingCore`; the model never computes a metric (§4). |

Why inside the app: the app already holds the synced and local stores behind `TrainingModel`, so there is no second process
opening a SwiftData store that CloudKit is mirroring. The cost is that the server is only there while the app runs; a read-only
command-line server on the same registry can follow if that hurts.

## 2. What data the Mac has

Activities and the profile live in the local-only store (`icloud-healthkit-compliance-architecture.md`). They reach the Mac from
the iPhone through the link session (`LinkSender` and `LinkReceiver` in TrainingApp, MAC-103), which mirrors the iPhone's
workouts, deletions included. It is not iCloud. So an analysis can be **as old as the last link**.

Every read result therefore carries `dataAsOf`: the start of the newest activity and when the Mac was last linked. The model is
told to say so when the data is stale (KIT-25).

## 3. Transport and security

- The listener binds to `127.0.0.1` only, on a fixed port the preference shows.
- A bearer token, kept in the Keychain, is required on every request. The preference shows it, can copy it and can regenerate it,
  which disconnects the clients.
- The `Host` and `Origin` headers are checked: any web page the athlete visits can send requests to localhost, and this is health data.
- The shim reads the token from the `TRAINING_MCP_TOKEN` environment variable (reading the Keychain item is not built), forwards over stdio, and answers with a plain message
  when the app is not running or the server is switched off ("The Training server is off: switch it on in Settings").
- The transport details (Streamable HTTP and how Claude Desktop and Claude Code reach a local server) are checked against the
  current MCP client documentation when the shim is built (KIT-22). The Messages API connector is for remote servers only and is
  not used.

**The listener (KIT-14).** `LocalMCPServer` (TrainingToolsMCP) binds `127.0.0.1:8765`; `MCPHTTPHandler` judges each request on its
head, before reading a body: the `Host` must be `127.0.0.1` or `localhost` with that port (else 403), there must be **no**
`Origin` at all (403; no client served here is a browser), the bearer token must match (401), and only `POST /mcp` with a JSON body
of at most 1 MiB is read. It is a small part of Streamable HTTP, enough for the shim: one request per connection, one JSON body
back, `202` for a notification, `405` for `GET`, no event stream and no session. A client that does not send its whole request
within 2 seconds for the headers, which carry the token, and 10 for the body is cut off, and at most 16 connections are open. If
the system ends the listener, the server stops and tells the app.

The Mac app (`TrainingServer` in TrainingAppKit) serves the read and draft tools (§5) on the model it shows, with the athlete profile the iPhone
sent; without one, a call says to link the iPhone. It needs the `com.apple.security.network.server` entitlement. The token is made
on first use and kept in the data protection Keychain. The server starts only when switched on in the app's Settings, which
also shows, copies and replaces the token (KIT-18). Stopping waits until the port is free, so a restart on it succeeds. Because the app is sandboxed and owns the Keychain item, the shim
cannot read the token from there: it takes it from `TRAINING_MCP_TOKEN`.

## 4. Tools

The tool set is §11.2 of the design doc, with these names; none of it is registered yet (only the framework exists:
`ToolRegistry`, `ToolSchema`, `PlanSandbox`).

- **Read** (KIT-15): `get_athlete_profile` (thresholds and zones per sport, the grade-cost curve in use and from when, body mass, and the weekdays the athlete can run on with the run types wanted there, KIT-35),
  `list_activities(range, sport?)` (summaries only, never streams), `get_fitness_metrics(range, resolution)`,
  `get_period_stats`, `get_cycle_stats`, `list_workouts`, `get_workout` (steps, KIT-29), `list_planned_activities(range)`, `list_cycles`, `list_races`, `list_courses`,
  `evaluate_plan(scope)`. Activity detail (zone time, splits) comes from a `get_activity` tool; samples only on request, downsampled.
- **Metrics** (KIT-19): everything a model would otherwise have to calculate (load, CTL, ATL, TSB, ramp rate, monotony, zone
  time, trends, comparing two periods) returns from code, with its **definition, unit and window** next to the number.
- **Write, sandbox only** (KIT-20): `add_planned_activity`, `move_planned_activity`, `remove_planned_activity`, `create_workout`,
  `layout_cycles`, `diff_sandbox`, and the read-only `simulate_plan_change` (KIT-21). Every mutating tool re-runs `PlanEvaluator` and returns the findings.
- **Write, saved at once** (KIT-26): `add_race` and `update_race` (§5).
- **Courses** (KIT-42): `get_course` reads a course's length, climb and a height profile, and where it misses a test
  segment. `rename_course`, `cut_course`, `create_course_from_activity` and `set_template_course` (a performance
  test's default course and segment) save at once, through the host's `TrainingModel`
  (`registerCourseWriteTools()`, `ToolContext.courses`), so that done workouts keep the course they were run on.
  A planned workout's course and segment (`courseID`, `testSegmentID` on `add_planned_activity` and
  `move_planned_activity`) are part of the draft. No tool sends or takes a course's line: lines are drawn in the app,
  and none is deleted through a tool.
- **Output policy** (KIT-23): row and byte caps, paging, summaries by default and a local log of every call (§6).

## 5. Writing: one draft, approved in the app (KIT-20)

A `TrainingPlan` is a first-class object with a status (draft, active, archived, cancelled); workouts and cycles belong to it
through `planID`, and only the active plan feeds the fitness series. For the plan, Claude works in **one sandbox per server session**
(`PlanSandbox`), and nothing reaches the stores until the athlete approves the draft in the Mac app. Committing is not a tool.

**Races are the exception (KIT-26).** `add_race` and `update_race` save to the race store at once, with no draft and no
approval (decided 2026-12-23). There is no delete tool, and `add_race` refuses a second race with the same name on the same
day. They set name, day, priority, distance, course (an existing one, from `list_courses`), race-day target (pace, heart
rate or effort) and hand-set load; `update_race` changes only what is given and can clear course, target and load. The saved
race is also handed to the draft, so its findings count it. They are registered apart from the other tools
(`registerRaceWriteTools()`), and the app gives them a `RaceStore` that saves through `TrainingModel` (APP-79).

**Two kinds of draft.** By default the tools edit the current plan. `start_draft_plan` starts a new plan instead, empty or as a
copy of the current plan's workouts from today on (not yet completed) and its cycles. Approving it stores a new `TrainingPlan`
with copies (new ids) and makes it the current one; the old plan keeps everything, cancelled and dated that day if an activity
completed one of its workouts, a draft otherwise (the same rule as `TrainingModel.save(_:asOf:)`). `reset_draft` returns to an
unchanged copy of the current plan.

**Tools.** `start_draft_plan`, `reset_draft`, `create_workout`, `add_planned_activity` (up to 100 a call),
`move_planned_activity` (day, workout or load; a new day leaves its micro-cycle to the date, a new workout drops the
hand-set load), `remove_planned_activity`, `layout_cycles` (a new plan's draft only, so the
current plan's cycle history is never rewritten; its micro cycles are 7, 10 or 14 days long) and `diff_sandbox`, which reads the draft back, its cycles with their
phase and load role included, so that a later conversation can pick the draft up. Each change returns what
`PlanEvaluator` finds from today on, including planned runs that don't fit the weekday preferences (`weekdayPreference`, KIT-36). The longest-run rule and, for a plan that stores its paradigm, the paradigm rules run too (KIT-31). The read tools keep showing
the approved plan.

**What if (KIT-21).** `simulate_plan_change` compares the approved plan with the draft, plus workouts added (a day with a
library or drafted workout, a TRIMP load, or both) or removed for that call only. It returns load, CTL, ATL and TSB of both,
by day or week, the guardrail findings that are new or gone, and the assumptions. Both series come from the sandbox's one
snapshot (`PlanSandbox.compare`), so they differ only by the plan. It changes neither the draft nor the stores.

**What the tools refuse.** Changing or removing a completed or past workout, adding one in the past or more than two years
ahead, and editing library
workouts (Claude makes a new one with `create_workout` instead, since a library workout is shared between plans). A workout made
for the draft is stored only if the approved draft plans it.

**What committing refuses**, before writing anything:

- the draft changed after the athlete saw it (`SandboxDiff.revision`);
- a day the draft changes has passed since it was drafted;
- the plan changed in the stores after the draft started: another plan was activated, what the draft changes or replaces
  (for a new plan, the cycles too) is no longer as it was, or a library workout it schedules was deleted;
- a removed planned workout that an activity has since completed.

Only what the draft added, changed or removed is written, so the athlete's other edits made meanwhile stay.

**WorkoutKit.** Nothing is scheduled from the draft. The Mac does not schedule; the iPhone gets an approved plan through iCloud
and schedules it as any other.

**Lifetime.** A draft is lost if it isn't approved before the server is switched off or the app quits. While nothing is
drafted, each call takes a fresh snapshot.

## 6. Privacy and output size (KIT-23)

Off by default; the first time it is switched on the athlete sees what leaves the process: activity summaries, zones, load and
plans, to the client they connected.

**What leaves the process**, and only in the answer to a call:

| Tool | Health and personal fields |
|---|---|
| `get_athlete_profile` | heart-rate rest, maximum, threshold and zone method; threshold pace; power thresholds; height; body mass; grade-cost curve; main sport; week start; **time zone** (which places the athlete roughly); **the weekdays and parts of the day the athlete can run**, run types per day, runs per day, track access |
| `list_activities`, `get_activity` | id, day, sport, **title**, duration, distance, average heart rate, load, zone time; in detail also perceived effort, elevation gain and loss, cadence, temperature, power decoupling, kilometre splits, workout steps, best efforts |
| `get_activity` with `streams` | heart rate and speed, averaged into at most 500 points each |
| `get_fitness_metrics`, `get_load_status`, `get_period_stats`, `compare_periods`, `evaluate_plan` | load, fitness, fatigue, form, totals and findings (a finding can name a race) |
| `get_workout` | workout **names**, purpose and session type, the steps (durations, distances, targets, with heart rates from the athlete's zones), template **parameter names** and values; the day of a planned workout; an estimate of distance, duration and load from earlier activities |
| `get_cycle_stats` | the same totals and fitness per training cycle, with **cycle names** |
| `list_planned_activities`, `list_workouts`, `list_cycles`, `list_races` | the plan: days, **workout, cycle and race names**, sports, distances, hand-set loads; for planned workouts an estimate of distance, duration and load from earlier activities; races also their course and race-day target |
| `list_courses`, `add_race`, `update_race` | course ids, **names** and lengths (never the line); the race saved, as `list_races` gives it |
| `get_course` and the course write tools | a course's name, length, climb, descent and heights along it; where a segment fits on it, in meters. Never a position |
| `simulate_plan_change` | projected load, fitness, fatigue and form, findings, and the drafted plan's name |
| `diff_sandbox` and the draft tools' results | the same of the draft, and its findings |

Every result also carries `dataAsOf` (KIT-25): `latestActivityStart`, when the newest activity started, and `lastPhoneLink`,
when the Mac last heard from the iPhone. Both are ISO 8601 in the athlete's time zone and left out when unknown. Workouts reach
the Mac only over that link, so the instructions and `get_athlete_profile` tell the model to check them before judging recent days.
A link is not proof that the Mac has everything: the iPhone also connects only to compare, and the athlete can decline an upload.

Titles and names are free text the athlete typed, and are sent as written.

**Never returned:** the athlete's name, sex, date of birth and picture; notes; routes, coordinates and the area an activity
covered; samples other than the two streams asked for by name (which are every sample when an activity
has no more than the points asked for); the watch's battery; which devices measured; shoes and tags. A test (`OutputPolicyTests`) holds every read
tool to the name, sex, birth date, notes and location.

**Size.** Summaries by default: lists give a workout's block count, and `get_workout` its steps, for at most 30 ids a call. Lists come in pages of at most 100 (`offset`, `nextOffset`); daily fitness rows cover at most 186
days (weekly ones, two years); `evaluate_plan` returns at most 200 findings over at most two years; streams only when named. On top
of this, `MCPServer` replaces any result over 64 KiB with an error saying to narrow the call.

**Log.** Every `tools/call` is recorded: the time, the tool, the arguments, whether it succeeded and the bytes sent, never the
result. Only arguments the tool declares are kept, and a value that isn't a number, date, id or single word is written as `…`.
`ToolCallLog` keeps the last 500 in a file on the Mac, which the app shows in Settings and can clear; each is also written to the
system log (category `Tools`).

**Shipped so far (KIT-15, first slice):** `get_athlete_profile`, `list_activities` and `get_fitness_metrics`, registered by
`ToolRegistry.trainingReadTools()`. Dates are `yyyy-MM-dd` in the athlete's time zone and both ends are included. A day's TSB is the
morning value (the previous day's CTL minus ATL); a weekly row carries `daysIncluded` so a partial week is visible. TrainingApp needs
no change.

**Then (KIT-15, second slice):** `list_planned_activities`, `list_cycles`, `list_races`, `list_workouts`, `get_period_stats` and `evaluate_plan`. All read the committed stores, so planned activities and cycles are those of the active plan. `evaluate_plan` runs the guardrail rules on the projected series. Since KIT-31 it, the draft findings and `simulate_plan_change` also run the longest-run rule and the paradigm rules: the planned runs from today on, with the runs done in the look-back before it, and the paradigm the plan stores (none: no paradigm rules; the paradigm's guardrail overrides apply too). Intensity distribution is checked for micro-cycles that begin after today, and a hard-session count of the micro-cycle under way is dated today. Runs already done count only for the longest run: their intensity isn't known, so they add to no hard-session count or spacing. Case names are `snake_case` (`ToolNames.snake`), only for enums without associated values. **Then (KIT-15, third slice):** `get_activity` (id from `list_activities`): summary, load, zone time, kilometre splits from the speed samples, workout steps and best efforts. `heart_rate` and `speed` streams come only when named in `streams`, averaged into at most `maxPoints` buckets (100 default, 500 most). No route, location or notes.

**Workout steps (KIT-29):** `get_workout` takes `workoutIDs`, `plannedIDs` or both, at most 30 together, and returns each
workout once however often it is planned: its blocks and repetitions, each step's kind, duration or distance (neither is an open
step), target and companion target (fields named as `create_workout` takes them), the sums of the timed and of the distance steps,
and the template's parameter values (durations in seconds, as stored). A zone target also carries the heart rates it stands for,
computed by `StepTargetResolver` with the zones in force on the planned day (today for `workoutIDs`). Where those differ from
today's, the workout is returned again, and it and its planned workouts carry the same `zonesOn` day. By default planned
workouts are the approved ones, as `list_planned_activities` lists them, plus those only the draft has; `draft: true` reads them
as `diff_sandbox` does. Workouts made for the draft are readable either way and marked `inDraft`. Unknown ids come back in
`missing`. It is a tool of its own, not an option on the lists, so that a page of a list stays small.

**Metrics (KIT-19):** `get_load_status` (CTL, ATL, TSB, acute:chronic ratio, CTL ramp per week over 7 and 28 days, load over 7 and 28 days, monotony, strain), `compare_periods` (two ranges, differences, fractions and per-day figures) and `explain_metric` (the definition, unit and tool of each metric). `get_activity` also returns power decoupling when an activity has power and heart rate. Load windows follow calendar days, and the result says how many days each covers and whether any day in it is projected or warming up. Definitions are built from the engine's own constants. Every figure is computed by TrainingCore, so the model interprets and never calculates. GAP is not yet a tool (it needs the grade-cost fit per run).

## 7. Build order

Tools first, then the transport, then the app: KIT-15 and KIT-19 (tools), KIT-16 and KIT-22 (adapter and shim, tried against a
test store), KIT-17 (connect to Claude), KIT-14 and KIT-18 (the server and the switch in the Mac app), KIT-23 and KIT-25, then
KIT-20 and KIT-21 (the draft plan and simulate), and KIT-24 (a first real analysis and planning session with the triphasic skill).

## 8. Open questions

- What inputs the Run Elite skill expects from the data (weekly volume per phase, race speed and the like), and which tool returns them.
- Which Mac app hosts the server: the Mac planning app (MAC) that holds the linked activities.

## 7. The adapter and the stdio shim (KIT-16, KIT-22)

**Verified against the MCP specification (2025-06-18) and the Claude Code and Claude Desktop documentation, 2026-12-22.** Both clients start a local server as a subprocess and speak JSON-RPC over its standard input and output, one message per line with no embedded newline. The server writes only messages to standard output and logs to standard error (Claude Desktop keeps them in `~/Library/Logs/Claude/mcp-server-NAME.log`). A server that offers tools declares the `tools` capability and answers `initialize`, then `tools/list` and `tools/call`. A tool that fails returns `isError: true`, and protocol faults are JSON-RPC errors. A server that must run inside the app therefore needs a shim, as decided.

- `TrainingToolsMCP` (library): `MCPServer` answers one JSON-RPC message at a time from a `ToolRegistry` and knows nothing about transport. `StdioTransport` reads and writes lines. `ForwardingServer` is the shim's logic: it forwards each message to the app over HTTP with the bearer token, and turns "nothing is listening" or "wrong token" into a message the model can relay.
- `training-mcp-demo` (executable): the read tools over a small made-up in-memory store, to try the tools in Claude before the app hosts the real server (KIT-14).
- `training-mcp-shim` (executable): reads `TRAINING_MCP_TOKEN` and `TRAINING_MCP_URL` (default `http://127.0.0.1:8765/mcp`, loopback only). The HTTP listener it talks to is KIT-14, and it must answer every POST with a single JSON body: no event stream and no session id, because the shim sends `Accept: application/json` and keeps no session. It maps 401 and 403 to "token refused", 404 and 503 to "server off", 202 and 204 to "no answer", and a timeout to "did not answer in time".

Setting up Claude Code and Claude Desktop (KIT-17): [`../mcp-setup.md`](../mcp-setup.md).
