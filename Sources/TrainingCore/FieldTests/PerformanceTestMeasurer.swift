import Foundation

/// Measures a performance test's result from the activity linked to its plan (TRN-57).
///
/// - A ``WorkoutPurpose/climbTimeTrial`` is the time of its climb step, from the lap press at the foot to the one at
///   the top. It needs the Watch's recorded steps: nothing else says where the climb began.
/// - A ``WorkoutPurpose/timeTrial3K`` or ``WorkoutPurpose/timeTrial5K`` is the time of its distance step. Without
///   recorded steps it is the activity's fastest stretch of that distance (``PerformanceTestResult/isEstimated``).
/// - A ``WorkoutPurpose/driftRun`` compares speed per heartbeat in the two halves of its steady step, with
///   grade-adjusted speed when the run has altitude, so a hilly loop doesn't read as drift.
/// - A ``WorkoutPurpose/lthrTest`` is the distance and pace of its 30 minutes, with the heart rate of the last 20.
///
/// A climb's and a time trial's time is the Watch's step duration, which leaves out pauses. A drift run and the
/// 30-minute test are timed by their window on the clock. Speed readings are cleaned of GPS spikes as for best efforts.
public struct PerformanceTestMeasurer: Sendable {
    /// The least a time trial may fall short of its distance, as a fraction of it.
    static let minimumDistanceFraction = 0.98
    /// The least of a half of a drift run, or of an effort, that must have speed, as a fraction of it.
    static let minimumSpeedCoverage = 0.8
    /// Speed samples further apart than this, in seconds, are a pause.
    static let speedGapSeconds: TimeInterval = 15

    private let fieldTest: FieldTestMeasurer

    /// Creates a measurer.
    ///
    /// - Parameter fieldTest: Locates timed efforts and averages heart rate.
    public init(fieldTest: FieldTestMeasurer = FieldTestMeasurer()) {
        self.fieldTest = fieldTest
    }

    /// The result of the test `workout` describes, measured from `activity`.
    ///
    /// - Parameters:
    ///   - activity: The activity linked to the test's plan.
    ///   - workout: The workout of that plan; its ``StructuredWorkout/purpose`` says what to measure.
    ///   - tags: The tags the activity shows (``TrainingModel/tags(for:)``).
    ///   - gradeModel: The cost of running up and down hills, for a drift run.
    /// - Returns: The result, or `nil` when `workout` isn't a performance test (a max heart rate test isn't one).
    /// - Throws: ``FieldTestError`` when the test can't be measured.
    public func measure(
        _ activity: Activity, workout: StructuredWorkout, tags: [ActivityTag] = [],
        gradeModel: some GradeCostModel = StandardGradeCostModel()
    ) throws(FieldTestError) -> PerformanceTestResult? {
        switch workout.purpose {
        case .general, .maxHRTest:
            return nil
        case .climbTimeTrial:
            let (index, _) = try mainStep(of: workout)
            guard let step = try recordedStep(index, of: activity, workout: workout), step.duration > 0
            else { throw .effortNotLocated }
            return result(
                activity, workout: workout, tags: tags, window: step.start...step.end, seconds: step.duration,
                distance: step.distanceMeters ?? distance(of: activity, in: step.start...step.end),
                ascent: step.elevationAscendedMeters, fallbackHeartRate: step.averageHeartRateBPM
            )
        case .timeTrial3K, .timeTrial5K:
            return try timeTrial(activity, workout: workout, tags: tags)
        case .driftRun:
            return try driftRun(activity, workout: workout, tags: tags, gradeModel: gradeModel)
        case .lthrTest:
            let effort = try fieldTest.effortWindow(in: activity, workout: workout)
            let window = effort.window
            let windowStart = window.upperBound.addingTimeInterval(-FieldTestMeasurer.lactateThresholdWindowSeconds)
            let last20 = windowStart...window.upperBound
            // The same refusal as the threshold heart rate: a plan-timed window that ends in a cooldown isn't the effort.
            if effort.isEstimatedFromPlan,
               let average = try? fieldTest.averageHeartRate(in: activity.heartRate, over: last20),
               !fieldTest.endsInEffort(activity.heartRate, window: window, average: average) {
                throw .effortNotLocated
            }
            return result(
                activity, workout: workout, tags: tags, window: window,
                seconds: window.upperBound.timeIntervalSince(window.lowerBound),
                distance: distance(of: activity, in: window), heartRateWindow: last20,
                isEstimated: effort.isEstimatedFromPlan
            )
        }
    }

    /// The position and goal of a climb's or time trial's effort: the last work step.
    private func mainStep(of workout: StructuredWorkout) throws(FieldTestError) -> (index: Int, goal: StepGoal) {
        let work = PaceHistory.expandedSteps(of: workout).enumerated().filter { $0.element.step.kind == .work }
        guard let last = work.last else { throw .effortNotLocated }
        return (last.offset, last.element.step.goal)
    }

    /// The Watch's record of the planned step at `index`; `nil` when the activity has no steps that fit the plan.
    ///
    /// Throws when the steps fit but this one was skipped, so no other way of locating it invents one.
    private func recordedStep(
        _ index: Int, of activity: Activity, workout: StructuredWorkout
    ) throws(FieldTestError) -> ActivityStep? {
        guard let aligned = ActivityStepAligner.align(activity.steps, with: workout) else { return nil }
        guard let step = aligned[index] else { throw .effortNotLocated }
        return step
    }

    private func timeTrial(
        _ activity: Activity, workout: StructuredWorkout, tags: [ActivityTag]
    ) throws(FieldTestError) -> PerformanceTestResult {
        let (index, goal) = try mainStep(of: workout)
        guard case .distance(let meters) = goal else { throw .effortNotLocated }
        let enough = meters * Self.minimumDistanceFraction

        if let step = try recordedStep(index, of: activity, workout: workout) {
            guard step.duration > 0,
                  let covered = step.distanceMeters ?? distance(of: activity, in: step.start...step.end)
            else { throw .insufficientSpeed }
            guard covered >= enough else { throw .distanceTooShort(recordedMeters: covered) }
            return result(
                activity, workout: workout, tags: tags, window: step.start...step.end, seconds: step.duration,
                distance: meters, ascent: step.elevationAscendedMeters, fallbackHeartRate: step.averageHeartRateBPM
            )
        }

        let track = track(of: activity)
        guard track.totalMeters > 0 else { throw .insufficientSpeed }
        var stretch = track.fastestStretch(meters: meters)
        // As for best efforts: a run a hair short of the distance counts, its time scaled up to it.
        if stretch == nil, meters - track.totalMeters <= max(meters * 0.005, 10),
           let first = activity.speed.map(\.time).min(), let last = activity.speed.map(\.time).max() {
            stretch = (first, last.timeIntervalSince(first) * meters / track.totalMeters)
        }
        guard let fastest = stretch else { throw .distanceTooShort(recordedMeters: track.totalMeters) }
        return result(
            activity, workout: workout, tags: tags,
            window: fastest.start...fastest.start.addingTimeInterval(fastest.seconds), seconds: fastest.seconds,
            distance: meters, isEstimated: true
        )
    }

    private func driftRun(
        _ activity: Activity, workout: StructuredWorkout, tags: [ActivityTag], gradeModel: some GradeCostModel
    ) throws(FieldTestError) -> PerformanceTestResult {
        let effort = try fieldTest.effortWindow(in: activity, workout: workout)
        let window = effort.window
        let middle = window.lowerBound.addingTimeInterval(
            window.upperBound.timeIntervalSince(window.lowerBound) / 2)
        let halves = [window.lowerBound...middle, middle...window.upperBound]
        let gradeAdjusted = GradeAdjustedPace(activity: activity, model: gradeModel)
        let track = track(of: activity)

        var speeds: [Double] = []
        var adjustedSpeeds: [Double] = []
        var heartRates: [Double] = []
        for half in halves {
            let length = half.upperBound.timeIntervalSince(half.lowerBound)
            let covered = track.moving(from: half.lowerBound, to: half.upperBound, minimumSpeed: 0)
            guard covered.seconds >= length * Self.minimumSpeedCoverage, covered.meters > 0
            else { throw .insufficientSpeed }
            speeds.append(covered.meters / covered.seconds)
            if let adjusted = gradeAdjusted?.speed(
                from: half.lowerBound.timeIntervalSince(activity.start),
                to: half.upperBound.timeIntervalSince(activity.start)
            ) {
                adjustedSpeeds.append(adjusted)
            }
            heartRates.append(try fieldTest.averageHeartRate(in: activity.heartRate, over: half))
        }
        // Grade-adjusted only if both halves have it: one of each would read the terrain as drift.
        let isGradeAdjusted = adjustedSpeeds.count == halves.count
        let used = isGradeAdjusted ? adjustedSpeeds : speeds
        let efficiencies = zip(used, heartRates).map { $0 / $1 }
        return result(
            activity, workout: workout, tags: tags, window: window,
            seconds: window.upperBound.timeIntervalSince(window.lowerBound),
            distance: distance(of: activity, in: window),
            driftPercent: (efficiencies[0] - efficiencies[1]) / efficiencies[0] * 100,
            isGradeAdjusted: isGradeAdjusted, isEstimated: effort.isEstimatedFromPlan
        )
    }

    private func track(of activity: Activity) -> DistanceTrack {
        DistanceTrack(
            speed: BestEffortCalculator(gapThresholdSeconds: Self.speedGapSeconds).cleaned(activity.speed),
            gapThresholdSeconds: Self.speedGapSeconds
        )
    }

    /// The meters covered in `window`, or `nil` when the speed readings don't cover enough of it.
    private func distance(of activity: Activity, in window: ClosedRange<Date>) -> Double? {
        let track = track(of: activity)
        let covered = track.moving(from: window.lowerBound, to: window.upperBound, minimumSpeed: 0)
        let length = window.upperBound.timeIntervalSince(window.lowerBound)
        guard covered.meters > 0, covered.seconds >= length * Self.minimumSpeedCoverage else { return nil }
        return covered.meters
    }

    private func result(
        _ activity: Activity, workout: StructuredWorkout, tags: [ActivityTag], window: ClosedRange<Date>,
        seconds: TimeInterval, distance: Double?, ascent: Double? = nil, driftPercent: Double? = nil,
        isGradeAdjusted: Bool = false, heartRateWindow: ClosedRange<Date>? = nil,
        fallbackHeartRate: Double? = nil, isEstimated: Bool = false
    ) -> PerformanceTestResult {
        let average = try? fieldTest.averageHeartRate(in: activity.heartRate, over: heartRateWindow ?? window)
        return PerformanceTestResult(
            purpose: workout.purpose, activityID: activity.id, activityStart: activity.start, seconds: seconds,
            distanceMeters: distance, averageHeartRateBPM: (average ?? fallbackHeartRate)?.rounded(),
            elevationAscendedMeters: ascent, driftPercent: driftPercent, isGradeAdjusted: isGradeAdjusted,
            isEstimated: isEstimated, weather: activity.weather, tags: tags
        )
    }
}
