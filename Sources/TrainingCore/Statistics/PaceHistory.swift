import Foundation

/// What the athlete's completed activities say about the paces they actually run (MVP2-35,
/// MVP2-111): for each activity, the time and distance spent in each heart-rate zone and, for an
/// activity linked to a planned workout, the time and distance of each of that workout's steps.
///
/// ``StatisticsCalculator`` forecasts a planned workout's expected duration and distance from this,
/// in place of ``AthleteProfile/paceModel``'s fixed threshold-pace table alone; see
/// ``StatisticsCalculator/projection(for:athlete:paceHistory:before:excluding:)``. Build one with
/// ``init(activities:plans:workouts:athlete:gapThresholdSeconds:)``, or keep
/// ``TrainingModel/paceHistory`` current with
/// ``TrainingModel/refreshPaceHistory(in:gapThresholdSeconds:)``.
///
/// Built from the speed and heart-rate streams, so an activity without either (a manual entry, a
/// treadmill run with no speed samples) contributes nothing.
///
/// A run with altitude contributes the *equivalent flat distance* of each stretch, not the distance it covered
/// (``GradeAdjustedPace``, IOS-182), so a hilly easy run is learned as the flat pace it was worth: a forecast is for a plan
/// without a course, which is flat ground.
public struct PaceHistory: Sendable, Equatable {
    /// Seconds and meters covered, which together give a pace.
    struct Sample: Sendable, Equatable {
        var seconds: Double = 0
        var meters: Double = 0

        static func += (lhs: inout Sample, rhs: Sample) {
            lhs.seconds += rhs.seconds
            lhs.meters += rhs.meters
        }
    }

    /// Where a step sits in its workout: the block's index and the step's index within the block.
    /// Repetitions of a block share a position.
    struct StepPosition: Sendable, Hashable {
        let block: Int
        let step: Int
    }

    /// One step of a workout in the order it's run, with block repetitions expanded.
    struct ExpandedStep: Sendable {
        let position: StepPosition
        /// Which repetition of the block this is, from 1.
        let repetition: Int
        let step: WorkoutStep
    }

    /// One planned step as it was actually run.
    struct StepObservation: Sendable, Equatable {
        let position: StepPosition
        let kind: StepKind
        /// The zone the step targeted (not the zone the heart rate reached), at least 1, so a
        /// recovery jog planned in zone 2 is compared with other zone-2 recoveries even when the
        /// heart rate was still high from the interval before it.
        let zone: Int
        /// `true` for a `.open` step, whose duration is only known from the activity.
        let isOpen: Bool
        /// Time and distance while moving (see ``PaceHistory/minimumMovingSpeed``), the same
        /// definition as the zone samples, so a step's pace and its zone's pace are comparable.
        let sample: Sample
        /// How long the step took, stops included — what an `.open` step's duration is learned from.
        let elapsedSeconds: Double
        /// The moving seconds the heart rate spent in each zone (1...5) during the step, which
        /// ``PlannedIntensityClassifier/expectedTimeInZones(_:athlete:paceHistory:before:excluding:)``
        /// learns from (TrainingApp IOS-173): a zone-1 recovery after a hard rep, say, that is mostly
        /// spent in zones 3 and 2 on the way down.
        var zoneSeconds: [Int: Double] = [:]
        /// The zone the step before it targeted, at least 1; `nil` for the first step.
        var previousZone: Int? = nil
    }

    /// One completed activity's pace evidence.
    struct Observation: Sendable, Equatable {
        let activityID: UUID
        let start: Date
        let sport: Sport
        let venue: Venue?
        let duration: TimeInterval
        /// Time and distance per heart-rate zone (1...5), from the speed stream binned by the heart
        /// rate at each moment.
        let zones: [Int: Sample]
        /// The workout of the plan the activity is linked to, if any.
        let workoutID: UUID?
        let templateID: UUID?
        /// The linked workout's steps, in order with repetitions expanded; empty when the activity
        /// isn't linked to a plan whose workout is known.
        let steps: [StepObservation]

        /// Total seconds over all zones.
        var zoneSeconds: Double { zones.values.reduce(0) { $0 + $1.seconds } }
    }

    let observations: [Observation]

    /// An empty history: every projection uses the athlete's pace model alone.
    public static let empty = PaceHistory(observations: [])

    /// The number of activities that contributed pace evidence.
    public var activityCount: Int { observations.count }

    init(observations: [Observation]) {
        self.observations = observations
    }

    /// Builds the history from `activities`.
    ///
    /// - Parameters:
    ///   - activities: The completed activities to learn from.
    ///   - plans: Plans the activities may be linked to (via ``Activity/linkedPlanID``).
    ///   - workouts: The workout library, for the linked plans' steps.
    ///   - athlete: Supplies the heart-rate zones in effect on each activity's date.
    ///   - gapThresholdSeconds: Samples further apart than this are a pause, not a stretch of
    ///     running; pass ``StatisticsCalculator/gapThresholdSeconds``.
    public init(
        activities: [Activity], plans: [PlannedActivity], workouts: [StructuredWorkout],
        athlete: AthleteProfile, gapThresholdSeconds: TimeInterval
    ) {
        let plansByID = Dictionary(plans.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let workoutsByID = Dictionary(workouts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        observations = activities.compactMap { activity in
            let workout = activity.linkedPlanID
                .flatMap { plansByID[$0] }
                .flatMap { workoutsByID[$0.workoutID] }
            return Self.observation(for: activity, workout: workout, athlete: athlete, gapThresholdSeconds: gapThresholdSeconds)
        }
    }

    /// Slower than this (1.8 km/h) is standing still or walking to a stop, not moving at a pace.
    /// Such stretches count towards neither a zone's nor a step's pace, so both are moving paces;
    /// a forecast's duration is moving time, except for `.open` steps, which take their elapsed time.
    static let minimumMovingSpeed = 0.5

    /// `activity`'s pace evidence, or `nil` when it has no usable speed or heart-rate stream, or no
    /// resolvable zone settings were in effect on its date.
    static func observation(
        for activity: Activity, workout: StructuredWorkout?, athlete: AthleteProfile,
        gapThresholdSeconds: TimeInterval
    ) -> Observation? {
        guard activity.speed.count > 1, !activity.heartRate.isEmpty,
              let settings = athlete.heartRateZoneSettings(asOf: activity.start)
        else { return nil }
        let zoneModel = HeartRateZoneModel(settings: settings)
        guard let boundaries = TimeInZoneBuilder.zoneBoundaries(zoneModel) else { return nil }

        let speed = activity.speed.sorted { $0.time < $1.time }
        let heartRate = activity.heartRate.sorted { $0.time < $1.time }
        let track = DistanceTrack(speed: speed, gapThresholdSeconds: gapThresholdSeconds)
        // A run with altitude counts the flat distance its ground was worth, so a hilly run doesn't make the forecasts of
        // flat ones slower (IOS-182). Any other activity, and a run without altitude, counts the distance it covered.
        // The curve in effect on the run's day, so a run keeps the grade-adjusted pace it had (IOS-189).
        let gradeAdjusted = GradeAdjustedPace(activity: activity, model: athlete.gradeCostModel(asOf: activity.start))

        var zones: [Int: Sample] = [:]
        // Each moving stretch's middle and zone, in time order, for the steps' own zones.
        var zonedSegments: [ZonedSegment] = []
        for segment in track.segments where segment.meters / segment.seconds >= minimumMovingSpeed {
            let midpoint = segment.start.addingTimeInterval(segment.seconds / 2)
            guard let bpm = interpolatedBPM(heartRate, at: midpoint, gapThresholdSeconds: gapThresholdSeconds) else { continue }
            let zone = TimeInZoneBuilder.zone(for: zoneModel.deltaHRRatio(for: bpm), boundaries: boundaries)
            guard zone >= 1 else { continue }
            let factor = costFactor(gradeAdjusted, activityStart: activity.start, from: segment.start, seconds: segment.seconds)
            zones[zone, default: Sample()] += Sample(seconds: segment.seconds, meters: segment.meters * factor)
            zonedSegments.append(ZonedSegment(midpoint: midpoint, seconds: segment.seconds, zone: zone))
        }
        guard !zones.isEmpty else { return nil }

        var steps: [StepObservation] = []
        if let workout, workout.sport.isSameFamily(as: activity.sport, venue: workout.venue, otherVenue: activity.venue) {
            steps = stepObservations(
                workout: workout, activity: activity, track: track, zoneModel: zoneModel, zonedSegments: zonedSegments,
                gradeAdjusted: gradeAdjusted
            )
        }

        return Observation(
            activityID: activity.id, start: activity.start, sport: activity.sport, venue: activity.venue, duration: activity.duration,
            zones: zones, workoutID: workout?.id, templateID: workout?.templateID, steps: steps
        )
    }

    /// What a stretch of `seconds` from `start` cost over flat ground at the same speed (``GradeAdjustedPace/averageCostFactor(from:to:)``);
    /// 1 without a grade-adjusted pace or where it has nothing for the stretch.
    private static func costFactor(
        _ gradeAdjusted: GradeAdjustedPace?, activityStart: Date, from start: Date, seconds: TimeInterval
    ) -> Double {
        guard let gradeAdjusted else { return 1 }
        let from = start.timeIntervalSince(activityStart)
        return gradeAdjusted.averageCostFactor(from: from, to: from + seconds) ?? 1
    }

    /// A moving stretch of an activity with the zone its heart rate was in.
    struct ZonedSegment: Sendable {
        let midpoint: Date
        let seconds: Double
        let zone: Int
    }

    /// Lays `workout`'s steps over `activity` in order. A `.time` step ends after its time and a
    /// `.distance` step once the speed stream has covered its distance; `.open` steps share the time
    /// the other steps leave over, which is the only way to tell where a lap-button step ended
    /// without lap data.
    private static func stepObservations(
        workout: StructuredWorkout, activity: Activity, track: DistanceTrack,
        zoneModel: HeartRateZoneModel, zonedSegments: [ZonedSegment], gradeAdjusted: GradeAdjustedPace?
    ) -> [StepObservation] {
        let expanded = expandedSteps(of: workout)
        guard !expanded.isEmpty, activity.duration > 0 else { return [] }

        let activityEnd = activity.start.addingTimeInterval(activity.duration)
        let averageSpeed = track.totalMeters / activity.duration
        var knownSeconds = 0.0
        var openCount = 0
        for expandedStep in expanded {
            switch expandedStep.step.goal {
            case .time(let seconds):
                knownSeconds += seconds
            case .distance(let meters):
                knownSeconds += averageSpeed > 0 ? meters / averageSpeed : 0
            case .open:
                openCount += 1
            }
        }
        let openSeconds = openCount > 0 ? max(0, (activity.duration - knownSeconds) / Double(openCount)) : 0

        var observations: [StepObservation] = []
        var cursor = activity.start
        // The stretches are in time order, as the steps are, so one pass hands each to its step.
        var segmentIndex = 0
        var previousZone: Int?
        for expandedStep in expanded {
            let step = expandedStep.step
            var end: Date
            switch step.goal {
            case .time(let seconds):
                end = cursor.addingTimeInterval(seconds)
            case .distance(let meters):
                end = track.time(reaching: track.meters(at: cursor) + meters) ?? activityEnd
            case .open:
                end = cursor.addingTimeInterval(openSeconds)
            }
            end = min(end, activityEnd)
            let seconds = end.timeIntervalSince(cursor)
            guard seconds > 0 else {
                // An open step the other steps left no time for (say the athlete stopped before the
                // cool-down was over) took no time; the steps after it may still have.
                if step.goal == .open { continue }
                break
            }
            let zone = max(zoneModel.intensityZone(for: step.target), 1)
            let moving = track.moving(from: cursor, to: end, minimumSpeed: minimumMovingSpeed)
            var zoneSeconds: [Int: Double] = [:]
            while segmentIndex < zonedSegments.count, zonedSegments[segmentIndex].midpoint < cursor { segmentIndex += 1 }
            while segmentIndex < zonedSegments.count, zonedSegments[segmentIndex].midpoint < end {
                zoneSeconds[zonedSegments[segmentIndex].zone, default: 0] += zonedSegments[segmentIndex].seconds
                segmentIndex += 1
            }
            observations.append(StepObservation(
                position: expandedStep.position, kind: step.kind, zone: zone, isOpen: step.goal == .open,
                sample: Sample(
                    seconds: moving.seconds,
                    meters: moving.meters * costFactor(gradeAdjusted, activityStart: activity.start, from: cursor, seconds: seconds)),
                elapsedSeconds: seconds,
                zoneSeconds: zoneSeconds, previousZone: previousZone
            ))
            previousZone = zone
            cursor = end
        }
        return observations
    }

    /// `workout`'s steps in the order they're run, with block repetitions expanded.
    static func expandedSteps(of workout: StructuredWorkout) -> [ExpandedStep] {
        var steps: [ExpandedStep] = []
        for (blockIndex, block) in workout.blocks.enumerated() where block.repetitions > 0 {
            for repetition in 1...block.repetitions {
                for (stepIndex, step) in block.steps.enumerated() {
                    steps.append(ExpandedStep(
                        position: StepPosition(block: blockIndex, step: stepIndex), repetition: repetition, step: step
                    ))
                }
            }
        }
        return steps
    }

    /// The heart rate at `time`, interpolated between the samples either side of it (`samples`
    /// sorted by time); `nil` when no sample is close enough to say.
    static func interpolatedBPM(_ samples: [HeartRateSample], at time: Date, gapThresholdSeconds: TimeInterval) -> Double? {
        var low = 0
        var high = samples.count
        while low < high {
            let mid = (low + high) / 2
            if samples[mid].time < time { low = mid + 1 } else { high = mid }
        }
        let after = low < samples.count ? samples[low] : nil
        let before = low > 0 ? samples[low - 1] : nil
        if let before, let after, after.time.timeIntervalSince(before.time) <= gapThresholdSeconds {
            let span = after.time.timeIntervalSince(before.time)
            guard span > 0 else { return after.bpm }
            let fraction = time.timeIntervalSince(before.time) / span
            return before.bpm + (after.bpm - before.bpm) * fraction
        }
        let nearest = [before, after].compactMap { $0 }
            .min { abs($0.time.timeIntervalSince(time)) < abs($1.time.timeIntervalSince(time)) }
        guard let nearest, abs(nearest.time.timeIntervalSince(time)) <= gapThresholdSeconds / 2 else { return nil }
        return nearest.bpm
    }
}
