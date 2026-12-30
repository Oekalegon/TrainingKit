import Foundation
import Testing
import TrainingCore
@testable import TrainingTools

@Suite("Race write tools and courses (KIT-26)")
struct RaceToolsTests {
    private let today = Date(timeIntervalSince1970: 1_766_232_000)  // 2025-12-20T12:00:00Z

    private struct World {
        var context: ToolContext
        var store: InMemoryStore
        var course: Course
    }

    private func makeWorld() async throws -> World {
        let store = InMemoryStore()
        let athlete = AthleteProfile.fixture()
        try await store.save(athlete)
        let course = Course(
            name: "Loop", points: [CoursePoint(latitude: 52, longitude: 4), CoursePoint(latitude: 52.1, longitude: 4)], source: .drawn)
        try await store.saveCourse(course)
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store, cycleStore: store, raceStore: store, athleteStore: store,
            courseStore: store)
        let context = ToolContext(stores: stores, sandbox: try await PlanSandbox(snapshotOf: stores), today: today, athlete: athlete)
        return World(context: context, store: store, course: course)
    }

    private func stored(_ world: World, _ id: UUID) async throws -> Race {
        try #require(await world.store.race(id: id))
    }

    @Test("a race is added with its course, target and load, and listed with them")
    func add() async throws {
        let world = try await makeWorld()
        let added = try await AddRaceTool().run(
            .init(
                name: " Marathon ", date: "2026-04-12", priority: .primary, distanceMeters: 42_195, courseID: world.course.id,
                target: .init(paceSecondsPerKm: 270), expectedLoadOverride: 300),
            context: world.context)
        let race = try await stored(world, added.race.id)
        #expect(race.name == "Marathon" && race.priority == .primary && race.courseID == world.course.id)
        #expect(race.specificPhaseTarget == .pace(secondsPerKilometer: 270) && race.expectedLoadOverride == 300)
        let listed = try await ListRacesTool().run(.init(from: "2026-04-12", to: "2026-04-12"), context: world.context)
        #expect(listed.races == [added.race])
        #expect(listed.races.first?.courseName == "Loop" && listed.races.first?.target?.paceSecondsPerKm == 270)
    }

    @Test("a trail race is added and listed as one, and update_race switches it off again")
    func trail() async throws {
        let world = try await makeWorld()
        let added = try await AddRaceTool().run(
            .init(name: "Ridge", date: "2026-04-12", priority: .primary, distanceMeters: 30_000, isTrail: true), context: world.context)
        #expect(added.race.isTrail)
        #expect(try await stored(world, added.race.id).isTrail)
        let updated = try await UpdateRaceTool().run(.init(id: added.race.id, isTrail: false), context: world.context)
        #expect(!updated.race.isTrail)
        #expect(try await stored(world, added.race.id).isTrail == false)
    }

    @Test("the same race on the same day is not added twice")
    func duplicate() async throws {
        let world = try await makeWorld()
        let input = AddRaceTool.Input(name: "Ten", date: "2026-03-01", priority: .tertiary, distanceMeters: 10_000)
        _ = try await AddRaceTool().run(input, context: world.context)
        await #expect(throws: RaceRefused.self) { try await AddRaceTool().run(input, context: world.context) }
    }

    @Test("the same add running many times at once saves one race")
    func concurrentAdds() async throws {
        let world = try await makeWorld()
        let input = AddRaceTool.Input(name: "Ten", date: "2026-03-01", priority: .tertiary, distanceMeters: 10_000)
        let added = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<20 {
                group.addTask { (try? await AddRaceTool().run(input, context: world.context)) != nil }
            }
            return await group.reduce(into: 0) { $0 += $1 ? 1 : 0 }
        }
        let listed = try await ListRacesTool().run(.init(from: "2026-03-01", to: "2026-03-01"), context: world.context)
        #expect(added == 1 && listed.races.count == 1)
    }

    @Test("an update can't turn a race into a twin of another, nor can a stray space hide one")
    func twins() async throws {
        let world = try await makeWorld()
        try await world.store.upsert([
            Race(name: "Ten ", date: try ToolDay.start(of: "2026-03-01", in: world.context.athlete.timeZone), priority: .tertiary,
                distanceMeters: 10_000)
        ])
        await #expect(throws: RaceRefused.self) {
            try await AddRaceTool().run(
                .init(name: "ten", date: "2026-03-01", priority: .tertiary, distanceMeters: 10_000), context: world.context)
        }
        let other = try await AddRaceTool().run(
            .init(name: "Ten", date: "2026-03-02", priority: .tertiary, distanceMeters: 10_000), context: world.context
        ).race.id
        await #expect(throws: RaceRefused.self) {
            try await UpdateRaceTool().run(.init(id: other, date: "2026-03-01"), context: world.context)
        }
        #expect(try await stored(world, other).date == ToolDay.start(of: "2026-03-02", in: world.context.athlete.timeZone))
    }

    @Test("a saved race counts in the draft made before it, without changing the draft")
    func draftSeesRace() async throws {
        let world = try await makeWorld()
        func load() async throws -> Double {
            let result = try await world.context.sandbox.compare(
                engine: DefaultSeriesEngine(), evaluator: PlanEvaluator(), today: today, through: today.addingTimeInterval(120 * 86_400))
            return result.proposed.metrics.reduce(0) { $0 + $1.load }
        }
        let before = try await load()
        _ = try await AddRaceTool().run(
            .init(name: "Ten", date: "2026-03-01", priority: .primary, distanceMeters: 10_000, expectedLoadOverride: 500),
            context: world.context)
        #expect(try await load() == before + 500)
        #expect(await world.context.sandbox.revision == 0)
    }

    @Test("bad input is refused and nothing is saved")
    func refusals() async throws {
        let world = try await makeWorld()
        let inputs: [AddRaceTool.Input] = [
            .init(name: "  ", date: "2026-03-01", priority: .primary, distanceMeters: 10_000),
            .init(name: "A", date: "2062-03-01", priority: .primary, distanceMeters: 10_000),
            .init(name: "A", date: "2026-03-01", priority: .primary, distanceMeters: 0),
            .init(name: "A", date: "2026-03-01", priority: .primary, distanceMeters: 10_000, courseID: UUID()),
            .init(name: "A", date: "2026-03-01", priority: .primary, distanceMeters: 10_000, target: .init()),
            .init(name: "A", date: "2026-03-01", priority: .primary, distanceMeters: 10_000, target: .init(paceSecondsPerKm: 240, effort: 5)),
            .init(name: "A", date: "2026-03-01", priority: .primary, distanceMeters: 10_000, target: .init(heartRateHighBPM: 160)),
            .init(name: "A", date: "2026-03-01", priority: .primary, distanceMeters: 10_000, expectedLoadOverride: -1),
            .init(name: "A", date: "2026-03-01", priority: .primary, distanceMeters: 10_000, expectedLoadOverride: 20_000),
        ]
        for input in inputs {
            await #expect(throws: (any Error).self) { try await AddRaceTool().run(input, context: world.context) }
        }
        let listed = try await ListRacesTool().run(.init(from: "1970-01-01", to: "2070-01-01"), context: world.context)
        #expect(listed.races.isEmpty)
    }

    @Test("an update changes only what is given, and clears what is asked")
    func update() async throws {
        let world = try await makeWorld()
        let id = try await AddRaceTool().run(
            .init(
                name: "Half", date: "2026-03-01", priority: .secondary, distanceMeters: 21_097, courseID: world.course.id,
                target: .init(heartRateLowBPM: 160), expectedLoadOverride: 150),
            context: world.context
        ).race.id
        let before = try await stored(world, id)
        #expect(before.specificPhaseTarget == .heartRate(beatsPerMinute: 160...160))

        _ = try await UpdateRaceTool().run(.init(id: id, priority: .primary), context: world.context)
        var expected = before
        expected.priority = .primary
        #expect(try await stored(world, id) == expected)

        let cleared = try await UpdateRaceTool().run(
            .init(id: id, clear: [.course, .target, .expectedLoadOverride]), context: world.context)
        #expect(cleared.race.courseID == nil && cleared.race.target == nil && cleared.race.expectedLoadOverride == nil)
        #expect(try await stored(world, id).name == "Half")
    }

    @Test("an update that asks for nothing, contradicts itself or names no race is refused")
    func updateRefusals() async throws {
        let world = try await makeWorld()
        let id = try await AddRaceTool().run(
            .init(name: "Five", date: "2026-03-01", priority: .tertiary, distanceMeters: 5_000), context: world.context
        ).race.id
        for input in [
            UpdateRaceTool.Input(id: id), .init(id: id, courseID: world.course.id, clear: [.course]), .init(id: UUID(), name: "x"),
        ] {
            await #expect(throws: RaceRefused.self) { try await UpdateRaceTool().run(input, context: world.context) }
        }
    }

    @Test("courses are listed with their length")
    func courses() async throws {
        let world = try await makeWorld()
        let output = try await ListCoursesTool().run(.init(), context: world.context)
        #expect(output.courses.map(\.id) == [world.course.id] && output.matched == 1)
        #expect(output.courses[0].distanceMeters > 11_000)
    }

    @Test("the write tools are registered apart from the read and draft tools")
    func registry() {
        var registry = ToolRegistry.trainingReadTools()
        #expect(!registry.schemas().contains { $0.name == "add_race" || $0.name == "update_race" })
        #expect(!ToolRegistry.trainingTools().schemas().contains { $0.name == "add_race" })
        registry.registerRaceWriteTools()
        #expect(Set(registry.schemas().filter(\.isMutating).map(\.name)) == ["add_race", "update_race"])
    }

    @Test("arguments decode from JSON, with the choices in the schema")
    func dispatch() async throws {
        let world = try await makeWorld()
        var registry = ToolRegistry()
        registry.registerRaceWriteTools()
        let json = #"{"name":"Ten","date":"2026-03-01","priority":"primary","distanceMeters":10000,"target":{"effort":7}}"#
        let data = try await registry.dispatch(name: "add_race", argumentsJSON: Data(json.utf8), context: world.context)
        #expect(try JSONDecoder().decode(RaceToolOutput.self, from: data).race.target?.effort == 7)
        let schema = try #require(registry.schemas().first { $0.name == "update_race" })
        let text = String(decoding: try JSONEncoder().encode(schema.inputSchema), as: UTF8.self)
        #expect(text.contains("expectedLoadOverride") && text.contains("secondary"))
    }
}
