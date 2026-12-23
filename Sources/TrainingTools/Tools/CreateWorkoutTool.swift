import Foundation
import TrainingCore

/// `create_workout`: adds a workout to the draft's library. It is stored only if an approved draft plans it.
public struct CreateWorkoutTool: TrainingTool {
    /// The workout.
    public struct Input: ToolInput {
        /// A step: how long, and how hard. Give at most one of `seconds` and `meters` (neither means open), and at most
        /// one target.
        public struct Step: Codable, Sendable {
            /// `warmup`, `work`, `recovery` or `cooldown`.
            public var kind: String
            public var seconds: Double?
            public var meters: Double?
            /// A whole heart-rate zone, 1 to 5.
            public var heartRateZone: Int?
            /// A pace range in seconds per kilometre, the faster (smaller) end.
            public var paceFastSecondsPerKm: Double?
            /// The slower end of the pace range.
            public var paceSlowSecondsPerKm: Double?
            public var powerMinWatts: Double?
            public var powerMaxWatts: Double?
            /// Perceived effort, 1 to 10.
            public var rpe: Int?

            public init(
                kind: String, seconds: Double? = nil, meters: Double? = nil, heartRateZone: Int? = nil,
                paceFastSecondsPerKm: Double? = nil, paceSlowSecondsPerKm: Double? = nil, powerMinWatts: Double? = nil,
                powerMaxWatts: Double? = nil, rpe: Int? = nil
            ) {
                self.kind = kind
                self.seconds = seconds
                self.meters = meters
                self.heartRateZone = heartRateZone
                self.paceFastSecondsPerKm = paceFastSecondsPerKm
                self.paceSlowSecondsPerKm = paceSlowSecondsPerKm
                self.powerMinWatts = powerMinWatts
                self.powerMaxWatts = powerMaxWatts
                self.rpe = rpe
            }
        }

        /// Steps done `repetitions` times.
        public struct Block: Codable, Sendable {
            public var repetitions: Int?
            public var steps: [Step]

            public init(repetitions: Int? = nil, steps: [Step]) {
                self.repetitions = repetitions
                self.steps = steps
            }
        }

        public var name: String
        /// For example `running` or `cycling`.
        public var sport: String
        /// `easy`, `long`, `interval`, `tempo`, `hill_repeats`, `recovery` or `race`.
        public var sessionType: String?
        public var blocks: [Block]

        public init(name: String, sport: String, sessionType: String? = nil, blocks: [Block]) {
            self.name = name
            self.sport = sport
            self.sessionType = sessionType
            self.blocks = blocks
        }

        public static let example = Input(
            name: "6 x 800 m", sport: "running", sessionType: "interval",
            blocks: [
                Block(
                    repetitions: 6,
                    steps: [
                        Step(
                            kind: "work", seconds: 180, meters: 800, heartRateZone: 4, paceFastSecondsPerKm: 225,
                            paceSlowSecondsPerKm: 235, powerMinWatts: 250, powerMaxWatts: 280, rpe: 7)
                    ])
            ])
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        /// Pass it to `add_planned_activity`.
        public var workoutID: UUID
    }

    public static let name = "create_workout"
    public static let description = """
        Makes a workout for the draft from blocks of steps (each a kind, a duration or distance, and at most one target: heart \
        rate zone, pace range, power range or perceived effort). A step's kind is warmup, work, recovery or cooldown; sessionType is \
        easy, long, interval, tempo, hill_repeats, recovery or race. Check list_workouts first and reuse one that fits. The workout \
        is stored only if the athlete approves a draft that plans it.
        """
    public static let isMutating = true

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let name = try DraftSupport.checkName(input.name)
        guard let sport = ToolSport.sport(named: input.sport) else { throw ListActivitiesTool.UnknownSport(text: input.sport) }
        var sessionType: SessionType?
        if let text = input.sessionType {
            guard let found = SessionType.allCases.first(where: { ToolNames.snake($0) == text }) else {
                throw DraftRefused("'\(text)' is not a session type.")
            }
            sessionType = found
        }
        guard (1...20).contains(input.blocks.count), input.blocks.allSatisfy({ (1...20).contains($0.steps.count) }) else {
            throw DraftRefused("A workout needs 1 to 20 blocks of 1 to 20 steps.")
        }
        let blocks = try input.blocks.map { block -> WorkoutBlock in
            let repetitions = block.repetitions ?? 1
            guard (1...100).contains(repetitions) else { throw DraftRefused("repetitions must be 1 to 100.") }
            return WorkoutBlock(steps: try block.steps.map(Self.step), repetitions: repetitions)
        }
        let workout = StructuredWorkout(name: name, sport: sport, blocks: blocks, sessionType: sessionType)
        try await context.sandbox.edit { $0.workouts.append(workout) }
        return Output(workoutID: workout.id)
    }

    private static func step(_ step: Input.Step) throws -> WorkoutStep {
        let kind: StepKind
        switch step.kind {
        case "warmup": kind = .warmup
        case "work": kind = .work
        case "recovery": kind = .recovery
        case "cooldown": kind = .cooldown
        default: throw DraftRefused("A step's kind is warmup, work, recovery or cooldown, not '\(step.kind)'.")
        }
        let goal: StepGoal
        switch (step.seconds, step.meters) {
        case (nil, nil): goal = .open
        case (let seconds?, nil) where seconds > 0 && seconds <= 86_400: goal = .time(seconds)
        case (nil, let meters?) where meters > 0 && meters <= 500_000: goal = .distance(meters)
        default: throw DraftRefused("A step takes a positive seconds (at most a day) or meters (at most 500 km), not both.")
        }
        var targets: [IntensityTarget] = []
        if let zone = step.heartRateZone {
            guard (1...5).contains(zone) else { throw DraftRefused("heartRateZone is 1 to 5.") }
            targets.append(.heartRateZone(zone))
        }
        if let range = try Self.range(step.paceFastSecondsPerKm, step.paceSlowSecondsPerKm, "pace") {
            targets.append(.pace(range))
        }
        if let range = try Self.range(step.powerMinWatts, step.powerMaxWatts, "power") {
            targets.append(.power(range))
        }
        if let effort = step.rpe {
            guard (1...10).contains(effort) else { throw DraftRefused("rpe is 1 to 10.") }
            targets.append(.rpe(effort))
        }
        guard targets.count <= 1 else { throw DraftRefused("A step takes one target at most.") }
        return WorkoutStep(kind: kind, goal: goal, target: targets.first)
    }

    private static func range(_ low: Double?, _ high: Double?, _ name: String) throws -> ClosedRange<Double>? {
        if low == nil, high == nil { return nil }
        guard let low, let high, low > 0, low <= high, high <= 10_000 else {
            throw DraftRefused("A \(name) range needs both ends, positive, the smaller first.")
        }
        return low...high
    }
}
