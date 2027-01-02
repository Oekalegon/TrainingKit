import Foundation

/// What a planned workout comes to when it is run on a course (APP-35): the course sets the distance, and its climbs
/// and descents the duration.
///
/// The steps are not changed. They are laid along the course in order, each at its own forecast pace multiplied by the
/// cost of the grade under it: a distance step takes its metres and longer uphill, a timed one takes its time and gets
/// less far. Steps the course ends before are not reached; course left over after the last step is run at easy pace.
///
/// Built by ``StatisticsCalculator/courseEstimate(for:on:athlete:paceHistory:before:excluding:courseIsMinimum:)``.
public struct CourseEstimate: Sendable, Hashable {
    /// The share by which the course and the steps' own distance must differ to be worth warning about.
    public static let notableDifference = 0.15
    /// The heart-rate zone the course left over after the last step is run in.
    public static let extraZone = 2

    /// One step of the workout, with block repetitions expanded, and how much of it the course has room for.
    public struct Step: Sendable, Hashable {
        /// Index of the step's block in the workout.
        public let block: Int
        /// Which repetition of the block this is, from 1.
        public let repetition: Int
        /// Index of the step in its block.
        public let index: Int
        /// The share of the step the course reaches: 1 for all of it, 0 when the course has ended before it. Where
        /// the course is only a minimum the rest is still run, and counted in ``distanceMeters`` and ``duration``.
        public let reached: Double
        /// The metres it covers on the course.
        public let distanceMeters: Double
        /// The seconds it takes on the course.
        public let duration: TimeInterval
    }

    /// The distance expected: the course's, or more where the course is only a minimum.
    public let distanceMeters: Double
    /// The duration expected over that distance.
    public let duration: TimeInterval
    /// The length of the course.
    public let courseMeters: Double
    /// What the steps come to on their own, on flat ground.
    public let stepsDistanceMeters: Double
    /// Every step in order.
    public let steps: [Step]
    /// The course left over after the last step, and the time it takes; 0 when the steps fill the course.
    public let extraMeters: Double
    /// The time ``extraMeters`` takes.
    public let extraDuration: TimeInterval
    /// The workout as it is run on the course, every step timed by what it takes there: for estimating its load. It
    /// keeps the workout's identity, so a refining estimator still finds earlier runs of it. Never stored.
    public let workout: StructuredWorkout

    /// Whether the course and the steps differ by ``notableDifference`` or more.
    public var differsNotably: Bool {
        guard stepsDistanceMeters > 0 else { return false }
        return abs(courseMeters - stepsDistanceMeters) / stepsDistanceMeters >= Self.notableDifference
    }
}

/// A course as stretches of one grade each, which steps are run along.
private struct CourseGround {
    struct Piece {
        let end: Double
        let factor: Double
    }

    let pieces: [Piece]
    let meters: Double

    init?(course: Course, model: some GradeCostModel) {
        let points = course.points.filter(\.hasValidCoordinate)
        var distances = [0.0]
        for (first, second) in zip(points, points.dropFirst()) {
            distances.append(distances[distances.count - 1] + first.distance(to: second))
        }
        guard let total = distances.last, total > 0 else { return nil }
        var profile = GradeSeries.Stretch()
        for (point, distance) in zip(points, distances) {
            guard let altitude = point.altitude, altitude.isFinite else { continue }
            profile.distances.append(distance)
            profile.altitudes.append(altitude)
        }
        var pieces: [Piece] = []
        // Short pieces, so a long straight between two points still follows its grade.
        var start = 0.0
        while start < total {
            let end = min(start + GradeSeries.window / 2, total)
            let grade = profile.grade(around: (start + end) / 2)
            pieces.append(Piece(end: end, factor: model.costFactor(atGrade: grade)))
            start = end
        }
        self.pieces = pieces
        meters = total
    }
}

/// The place along a course that the steps have reached.
private struct CourseRunner {
    let ground: CourseGround
    private(set) var position = 0.0
    private var index = 0

    // Written out: with private properties, older compilers make the memberwise initialiser private.
    init(ground: CourseGround) {
        self.ground = ground
    }

    /// Runs up to `limit` metres or `seconds`, whichever ends first, at `pace` seconds per metre on the flat.
    mutating func run(meters limit: Double, seconds: TimeInterval, pace: Double) -> (meters: Double, seconds: TimeInterval) {
        var covered = 0.0
        var spent = 0.0
        // The tolerance keeps a rounding remainder, too small to move the position, from looping for ever.
        while index < ground.pieces.count, limit - covered > 1e-6, seconds - spent > 1e-6 {
            let piece = ground.pieces[index]
            let cost = pace * piece.factor
            let step = min(piece.end - position, limit - covered, (seconds - spent) / cost)
            position += step
            covered += step
            spent += step * cost
            if piece.end - position < 1e-6 { index += 1 }
        }
        return (covered, spent)
    }
}

extension StatisticsCalculator {
    /// The distance and duration a planned `workout` comes to on `course`.
    ///
    /// - Parameters:
    ///   - workout: The planned workout.
    ///   - course: The course it is run on. Without heights it counts as flat.
    ///   - athlete: Supplies the zones, the pace model and the athlete's grade-cost curve.
    ///   - paceHistory: Earlier activities to forecast the paces from.
    ///   - cutoff: Only activities that started before this are used, normally the plan's date.
    ///   - excludedActivityID: An activity to leave out, e.g. the one the plan is linked to.
    ///   - courseIsMinimum: Whether the course is only the least the workout comes to, as for a test run over a
    ///     segment of it: the steps that don't fit are then still run, on the flat.
    /// - Returns: `nil` for a sport other than running, a course without length, a workout without steps, or an athlete
    ///   without heart-rate zones to pick paces by.
    public func courseEstimate(
        for workout: StructuredWorkout, on course: Course, athlete: AthleteProfile, paceHistory: PaceHistory = .empty,
        before cutoff: Date = .distantFuture, excluding excludedActivityID: UUID? = nil, courseIsMinimum: Bool = false
    ) -> CourseEstimate? {
        guard workout.sport == .running, athlete.currentHeartRateZoneSettings != nil,
            let ground = CourseGround(course: course, model: athlete.gradeCostModel(asOf: cutoff))
        else { return nil }
        let projections = stepProjections(
            for: workout, athlete: athlete, paceHistory: paceHistory, before: cutoff, excluding: excludedActivityID
        )
        guard !projections.isEmpty else { return nil }

        var runner = CourseRunner(ground: ground)
        var steps: [CourseEstimate.Step] = []
        var run: [WorkoutStep] = []
        var beyondMeters = 0.0
        var stepsMeters = 0.0
        var indexInRepetition = 0
        var previous: (block: Int, repetition: Int)?
        for projection in projections {
            if previous.map({ $0 != (projection.block, projection.repetition) }) ?? true { indexInRepetition = 0 }
            previous = (projection.block, projection.repetition)
            defer { indexInRepetition += 1 }

            guard let planned = projection.distanceMeters, planned > 0, projection.duration > 0 else { return nil }
            stepsMeters += planned
            let pace = projection.duration / planned
            let isDistance = if case .distance = projection.step.goal { true } else { false }
            var done = isDistance
                ? runner.run(meters: planned, seconds: .infinity, pace: pace)
                : runner.run(meters: .infinity, seconds: projection.duration, pace: pace)
            let reached = min(1, isDistance ? done.meters / planned : done.seconds / projection.duration)
            if courseIsMinimum, reached < 1 {
                let rest = (1 - reached) * planned
                beyondMeters += rest
                done.meters += rest
                done.seconds += rest * pace
            }
            steps.append(CourseEstimate.Step(
                block: projection.block, repetition: projection.repetition, index: indexInRepetition,
                reached: reached > 0.999 ? 1 : reached, distanceMeters: done.meters, duration: done.seconds
            ))
            if done.seconds > 0 {
                var step = projection.step
                step.goal = .time(done.seconds)
                run.append(step)
            }
        }

        var extra = (meters: 0.0, seconds: 0.0)
        let left = ground.meters - runner.position
        if left > 1 {
            let easy = WorkoutStep(kind: .cooldown, goal: .distance(left), target: .heartRateZone(CourseEstimate.extraZone))
            // Forecast as part of this workout, so the history is matched on the whole run and not on a short one.
            var lengthened = workout
            lengthened.blocks.append(WorkoutBlock(steps: [easy]))
            let forecast = stepProjections(
                for: lengthened, athlete: athlete, paceHistory: paceHistory, before: cutoff, excluding: excludedActivityID
            )
            guard let last = forecast.last, last.duration > 0 else { return nil }
            extra = runner.run(meters: .infinity, seconds: .infinity, pace: last.duration / left)
            var step = easy
            step.goal = .time(extra.seconds)
            run.append(step)
        }

        var fitted = workout
        fitted.blocks = [WorkoutBlock(steps: run)]
        return CourseEstimate(
            distanceMeters: runner.position + beyondMeters,
            duration: steps.reduce(extra.seconds) { $0 + $1.duration },
            courseMeters: ground.meters, stepsDistanceMeters: stepsMeters, steps: steps,
            extraMeters: extra.meters, extraDuration: extra.seconds, workout: fitted
        )
    }
}
