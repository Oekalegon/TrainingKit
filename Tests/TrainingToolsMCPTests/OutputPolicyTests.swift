import Foundation
import Testing
import TrainingCore
import TrainingTools
@testable import TrainingToolsMCP

@Suite("Output size, privacy and the tool-call log (KIT-23)")
struct OutputPolicyTests {
    private static let today = Date(timeIntervalSince1970: 1_766_232_000)  // 2025-12-20T12:00:00Z

    private actor Recorder {
        var calls: [ToolCall] = []
        func record(_ call: ToolCall) { calls.append(call) }
    }

    private struct World {
        var server: MCPServer
        var recorder: Recorder
        var activityID: UUID
        var workoutID: UUID
        var courseID: UUID
    }

    private func makeWorld(maximumResultBytes: Int = MCPServer.defaultMaximumResultBytes) async throws -> World {
        let store = InMemoryStore()
        let athlete = AthleteProfile(
            name: "Secretname", sex: .female, paceModel: PaceModel(thresholdPaceSecondsPerKilometer: 240),
            timeZone: TimeZone(identifier: "UTC")!,
            heartRateZoneHistory: [
                HeartRateZoneSettings(
                    effectiveDate: .distantPast, restingHeartRateBPM: 50, maxHeartRateBPM: 190, lactateThresholdHeartRateBPM: nil,
                    zoneMethod: .karvonen)
            ],
            dateOfBirth: Date(timeIntervalSince1970: 100_000_000))
        try await store.save(athlete)
        let start = Self.today.addingTimeInterval(-86_400)
        var activity = Activity(
            source: .manual, sport: .running, start: start, duration: 1_800, distanceMeters: 5_000,
            speed: (0..<1_800).map { SpeedSample(time: start.addingTimeInterval(Double($0)), metersPerSecond: 2.8) },
            geographicBounds: GeographicBounds(minLatitude: 59.912345, maxLatitude: 59.954321, minLongitude: 10.712345, maxLongitude: 10.754321))
        activity.notes = "Secretnote"
        try await store.upsert([activity])
        let course = Course(
            name: "Loop",
            points: [CoursePoint(latitude: 59.912345, longitude: 10.712345), CoursePoint(latitude: 59.954321, longitude: 10.754321)],
            source: .drawn)
        try await store.saveCourse(course)
        try await store.upsert([
            Race(name: "Race", date: Self.today, priority: .primary, distanceMeters: 5_000, courseID: course.id)
        ])
        let workout = try BuiltInWorkoutTemplates.easyRun.instantiate()
        try await store.upsert([workout])
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store, athleteStore: store,
            courseStore: store)
        let sandbox = try await PlanSandbox(snapshotOf: stores)
        let recorder = Recorder()
        let server = MCPServer(
            registry: .trainingReadTools(), maximumResultBytes: maximumResultBytes, onCall: { await recorder.record($0) }
        ) {
            ToolContext(stores: stores, sandbox: sandbox, today: Self.today, athlete: athlete)
        }
        return World(server: server, recorder: recorder, activityID: activity.id, workoutID: workout.id, courseID: course.id)
    }

    private func call(_ server: MCPServer, _ name: String, _ arguments: String) async throws -> (text: String, isError: Bool) {
        let message = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"\#(name)","arguments":\#(arguments)}}"#
        let data = try #require(await server.handle(Data(message.utf8)))
        let reply = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let result = try #require(reply["result"] as? [String: Any])
        let text = try #require((result["content"] as? [[String: Any]])?.first?["text"] as? String)
        return (text, result["isError"] as? Bool == true)
    }

    @Test("no tool returns the name, sex, birth date, notes or location")
    func neverReturned() async throws {
        let world = try await makeWorld()
        let range = #""from":"2025-12-01","to":"2025-12-31""#
        var calls = [
            ("get_athlete_profile", "{}"), ("list_workouts", "{}"), ("explain_metric", #"{"metric":"tsb"}"#),
            ("get_activity", #"{"id":"\#(world.activityID)","streams":["heart_rate","speed"]}"#),
            ("get_course", #"{"courseID":"\#(world.courseID)","testSegmentID":"\#(world.courseID)"}"#),
            ("get_cycle_stats", "{}"), ("get_workout", #"{"workoutIDs":["\#(world.workoutID)"]}"#),
            ("compare_periods", #"{"aFrom":"2025-12-15","aTo":"2025-12-20","bFrom":"2025-12-08","bTo":"2025-12-14"}"#),
        ]
        for name in [
            "list_activities", "get_fitness_metrics", "list_planned_activities", "list_cycles", "list_races", "list_courses", "get_period_stats",
            "evaluate_plan", "get_load_status",
        ] {
            calls.append((name, name == "get_load_status" ? "{}" : "{\(range)}"))
        }
        #expect(Set(calls.map(\.0)) == Set(ToolRegistry.trainingReadTools().schemas().map(\.name)), "a new tool needs a line here")
        for (name, arguments) in calls {
            let result = try await call(world.server, name, arguments)
            #expect(!result.isError, "\(name): \(result.text)")
            for secret in ["Secretname", "Secretnote", "female", "1973", "59.912", "59.954", "10.712", "10.754", "latitude", "longitude", "dateOfBirth"] {
                #expect(!result.text.localizedCaseInsensitiveContains(secret), "\(name) has \(secret)")
            }
        }
    }

    @Test("the largest page or range of each tool stays under the byte limit")
    func largestResults() async throws {
        let store = InMemoryStore()
        let athlete = AthleteProfile(
            name: "A", sex: .male, paceModel: PaceModel(thresholdPaceSecondsPerKilometer: 240), timeZone: TimeZone(identifier: "UTC")!,
            heartRateZoneHistory: [
                HeartRateZoneSettings(
                    effectiveDate: .distantPast, restingHeartRateBPM: 50, maxHeartRateBPM: 190, lactateThresholdHeartRateBPM: nil,
                    zoneMethod: .karvonen)
            ])
        try await store.save(athlete)
        let title = String(repeating: "Long title ", count: 6)
        let activities = (0..<400).map { index -> Activity in
            let start = Self.today.addingTimeInterval(Double(-index) * 43_200)
            var activity = Activity(
                source: .manual, sport: .running, start: start, duration: 3_600.123, distanceMeters: 10_123.456,
                heartRate: (0..<600).map { HeartRateSample(time: start.addingTimeInterval(Double($0) * 6), bpm: 100.123456 + Double($0 % 90)) },
                speed: (0..<600).map { SpeedSample(time: start.addingTimeInterval(Double($0) * 6), metersPerSecond: 2.812345678) })
            activity.title = title
            return activity
        }
        try await store.upsert(activities)
        // A ride in every week of the long plan below, so each cycle has totals, fitness and comparisons to report.
        try await store.upsert((0..<100).map { week in
            var ride = Activity(
                source: .manual, sport: .cycling, start: Self.today.addingTimeInterval(Double(week * 7 - 497) * 86_400),
                duration: 3_601.234 + Double(week) * 7.7, distanceMeters: 30_123.456 + Double(week) * 11.3)
            ride.importedLoad = 61.234567 + Double(week % 9)
            return ride
        })
        let workout = StructuredWorkout(name: title, sport: .running, blocks: [], sessionType: .easy)
        try await store.upsert([workout])
        try await store.upsert((1...150).map { PlannedActivity(workoutID: workout.id, date: Self.today.addingTimeInterval(Double($0) * 86_400)) })
        try await store.upsert((1...150).map {
            Race(name: title, date: Self.today.addingTimeInterval(Double($0) * 86_400), priority: .tertiary, distanceMeters: 5_000)
        })
        let macro = TrainingCycle(
            level: .macro, phase: .base, name: title, dateRange: Self.today.addingTimeInterval(-280 * 86_400)...Self.today.addingTimeInterval(273 * 86_400))
        try await store.upsert([macro] + (0..<(GetCycleStatsTool.maximumCycles - 1)).map { index in
            let start = macro.dateRange.lowerBound.addingTimeInterval(Double(index) * 7 * 86_400)
            return TrainingCycle(level: .micro, phase: .base, name: title, dateRange: start...start.addingTimeInterval(6 * 86_400), parentID: macro.id)
        })
        let step = WorkoutStep(
            kind: .work, goal: .distance(800.123), target: .heartRateZone(4), companionTarget: .pace(225.123456...235.654321))
        let sessions = (0..<GetWorkoutTool.maximumIDs).map { _ in
            StructuredWorkout(
                name: title, sport: .running,
                blocks: [
                    WorkoutBlock(steps: [step]), WorkoutBlock(steps: [step, step, step, step], repetitions: 6),
                    WorkoutBlock(steps: [step]),
                ])
        }
        try await store.upsert(sessions)
        let sessionIDs = sessions.map { "\"\($0.id)\"" }.joined(separator: ",")
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store, athleteStore: store)
        let sandbox = try await PlanSandbox(snapshotOf: stores)
        let server = MCPServer(registry: .trainingTools()) {
            ToolContext(stores: stores, sandbox: sandbox, today: Self.today, athlete: athlete)
        }
        let range = #""from":"2025-06-01","to":"2026-12-31""#
        for (name, arguments) in [
            ("list_activities", "{\(range),\"limit\":100}"), ("list_planned_activities", "{\(range)}"), ("list_races", "{\(range)}"),
            ("get_fitness_metrics", #"{"from":"2025-09-01","to":"2026-03-05","resolution":"daily"}"#),
            ("get_fitness_metrics", "{\(range),\"resolution\":\"weekly\"}"), ("evaluate_plan", "{\(range)}"), ("get_cycle_stats", "{}"),
            ("simulate_plan_change", #"{"to":"2026-06-23","resolution":"daily","add":[{"date":"2025-12-21","expectedLoad":900}]}"#),
            ("get_activity", #"{"id":"\#(activities[0].id)","streams":["heart_rate","speed"],"maxPoints":500}"#),
            ("get_workout", #"{"workoutIDs":[\#(sessionIDs)]}"#),
        ] {
            let result = try await call(server, name, arguments)
            #expect(!result.isError, "\(name): \(result.text.prefix(200))")
        }
    }

    @Test("a large draft's diff, with its cycles, stays under the byte limit")
    func largeDraft() async throws {
        let store = InMemoryStore()
        let athlete = AthleteProfile(
            name: "A", sex: .male, paceModel: PaceModel(thresholdPaceSecondsPerKilometer: 240), timeZone: TimeZone(identifier: "UTC")!,
            heartRateZoneHistory: [])
        try await store.save(athlete)
        let day: TimeInterval = 86_400
        let workout = StructuredWorkout(name: String(repeating: "Long title ", count: 8), sport: .running, blocks: [])
        try await store.upsert([workout])
        try await store.upsert((1...150).map { PlannedActivity(workoutID: workout.id, date: Self.today.addingTimeInterval(Double($0) * day)) })
        let race = Race(name: "Race", date: Self.today.addingTimeInterval(720 * day), priority: .primary, distanceMeters: 42_195)
        try await store.upsert([race])
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store, athleteStore: store)
        let sandbox = try await PlanSandbox(
            snapshotOf: stores, range: Self.today.addingTimeInterval(-day)...Self.today.addingTimeInterval(730 * day))
        let server = MCPServer(registry: .trainingTools()) {
            ToolContext(stores: stores, sandbox: sandbox, today: Self.today, athlete: athlete)
        }
        // A new, empty plan removes every workout of the current one; then it gets as many of its own.
        let planned = (1...100).map { index in
            let date = Self.today.addingTimeInterval(Double(index) * day).formatted(.iso8601.year().month().day())
            return #"{"date":"\#(date)","workoutID":"\#(workout.id)"}"#
        }.joined(separator: ",")
        for (name, arguments) in [
            ("start_draft_plan", #"{"name":"New","copyCurrent":false,"targetRaceID":"\#(race.id)"}"#),
            ("layout_cycles", #"{"raceID":"\#(race.id)","blocks":[{"phase":"base","weeks":52},{"phase":"build","weeks":50}]}"#),
            ("add_planned_activity", #"{"planned":[\#(planned)]}"#),
            ("diff_sandbox", "{}"),
        ] {
            let result = try await call(server, name, arguments)
            #expect(!result.isError, "\(name): \(result.text.prefix(200))")
            if name == "diff_sandbox" { #expect(result.text.contains(#""cyclesTruncated":true"#)) }
        }
    }

    @Test("a result over the byte limit is an error that says how to narrow it")
    func byteLimit() async throws {
        let world = try await makeWorld(maximumResultBytes: 200)
        let result = try await call(world.server, "get_athlete_profile", "{}")
        #expect(result.isError && result.text.contains("limit of 200"))
        #expect(await world.recorder.calls.map(\.succeeded) == [false])
    }

    @Test("daily rows are limited to half a year; weekly ones are not")
    func dailyRows() async throws {
        let world = try await makeWorld()
        let year = #""from":"2025-01-01","to":"2025-12-31""#
        let daily = try await call(world.server, "get_fitness_metrics", "{\(year),\"resolution\":\"daily\"}")
        #expect(daily.isError && daily.text.contains("weekly"))
        #expect(!(try await call(world.server, "get_fitness_metrics", "{\(year)}")).isError)
    }

    @Test("every call is recorded, with free text and undeclared arguments redacted")
    func log() async throws {
        let world = try await makeWorld()
        _ = try await call(
            world.server, "list_activities",
            #"{"from":"2025-12-01","to":"2025-12-31","limit":5,"sport":"my knee hurts","secret":"x"}"#)
        _ = try await call(world.server, "get_activity", #"{"id":"\#(world.activityID)","streams":["speed"]}"#)
        let calls = await world.recorder.calls
        #expect(calls.map(\.tool) == ["list_activities", "get_activity"])
        #expect(calls[0].arguments == ["from": "2025-12-01", "to": "2025-12-31", "limit": "5", "sport": "…"])
        #expect(!calls[0].succeeded && calls[0].resultBytes == 0)
        #expect(calls[1].arguments == ["id": world.activityID.uuidString, "streams": "speed"])
        #expect(calls[1].succeeded && calls[1].resultBytes > 0)
    }

    @Test("the log keeps the newest calls across launches and can be cleared")
    func logFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "calls.json")
        let log = ToolCallLog(file: file, capacity: 2)
        for tool in ["a", "b", "c"] {
            await log.record(ToolCall(date: Self.today, tool: tool, arguments: [:], succeeded: true, resultBytes: 1))
        }
        #expect(await ToolCallLog(file: file).entries().map(\.tool) == ["c", "b"])
        await log.clear()
        #expect(await ToolCallLog(file: file).entries().isEmpty)
    }
}
