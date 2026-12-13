import Foundation

extension PlannedIntensityClassifier {
    /// Roughly how long heart rate takes to rise through one zone at the start of a harder step.
    static let riseSecondsPerZone: TimeInterval = 20
    /// Roughly how long it takes to fall through one zone at the start of an easier step: slower than it rises.
    static let fallSecondsPerZone: TimeInterval = 40
    /// The most of a step the passage between zones takes, so that even a short step spends some time in its own zone.
    static let largestPassageShare = 0.75
    /// Seconds of evidence the step's prior split counts as: more observed time than this outweighs it.
    static let zonePriorSeconds: Double = 300
    /// After this many days an earlier step counts half as much as the newest one.
    static let zoneRecencyHalfLifeDays: Double = 60

    /// How long `workout` is expected to spend in each heart-rate zone (TrainingApp IOS-173), learned from the athlete's
    /// earlier runs where they say something about it, from its steps where they don't.
    ///
    /// Each step with a target the classifier can read (as for ``plannedTimeInZones(_:athlete:)``) gets a split over the
    /// zones, built up in three layers, each pulled towards the one before by ``zonePriorSeconds`` of pretend evidence:
    ///
    /// 1. **The plan**, with the heart rate's passage between zones: at the start of a step in another zone than the one
    ///    before, it passes through the zones in between (``passage(from:to:stepSeconds:)``). Blended with the zone mix
    ///    of the similar workouts the duration forecast learns from (``StatisticsCalculator/projection(for:athlete:paceHistory:before:excluding:)``),
    ///    which counts the more, the more of them there are: a recovery run whose like spent a third of their time in
    ///    zone 2 is expected to as well.
    /// 2. **Steps of the same kind and target zone** in earlier runs linked to a plan, by where their heart rate actually
    ///    was, the more alike in length the more they count.
    /// 3. **Of those, steps after a step of the same zone**: a zone-1 recovery after a zone-4 rep, which is mostly spent
    ///    coming down, rather than any zone-1 recovery.
    ///
    /// A step without a readable target counts under ``PlannedTimeInZones/noTargetSeconds`` and breaks the passage: the
    /// next step counts from its start. Earlier runs count less with age (``zoneRecencyHalfLifeDays``), from the newest
    /// one used.
    ///
    /// - Parameters:
    ///   - workout: The planned workout.
    ///   - athlete: Supplies current zone settings and the pace model the steps are timed with.
    ///   - paceHistory: Earlier activities; ``PaceHistory/empty`` for the plan alone.
    ///   - cutoff: Only activities that started before this are used, normally the plan's date.
    ///   - excludedActivityID: An activity to leave out, e.g. the one the plan is linked to.
    public func expectedTimeInZones(
        _ workout: StructuredWorkout, athlete: AthleteProfile, paceHistory: PaceHistory,
        before cutoff: Date, excluding excludedActivityID: UUID? = nil
    ) -> PlannedTimeInZones {
        let steps = plannedSteps(workout, athlete: athlete)
        let isForecast = steps.contains { !$0.hasFixedDuration }

        // The plan's own split per step, with the passages between zones.
        var priors: [[Double]?] = []
        var previous: Int?
        for step in steps {
            guard step.isExplicit else {
                priors.append(nil)
                previous = nil
                continue
            }
            let zone = min(max(step.zone, 1), 5)
            var split = [Double](repeating: 0, count: 5)
            var remaining = step.seconds
            if let previous {
                for part in Self.passage(from: previous, to: zone, stepSeconds: step.seconds) {
                    split[part.zone - 1] += part.seconds
                    remaining -= part.seconds
                }
            }
            split[zone - 1] += remaining
            priors.append(split.map { $0 / step.seconds })
            previous = zone
        }

        let candidates = paceHistory.observations.filter {
            $0.start < cutoff && $0.activityID != excludedActivityID
                && $0.sport.isSameFamily(as: workout.sport, venue: $0.venue, otherVenue: workout.venue)
        }
        var contributors: Set<UUID> = []

        // Layer 1: the similar workouts' mix, as much as their number and likeness say.
        var mix = [Double](repeating: 0, count: 5)
        var mixWeight = 0.0
        if let newest = candidates.map(\.start).max() {
            let plannedTotal = steps.reduce(0) { $0 + $1.seconds }
            var plannedShare: [Int: Double] = [:]
            for step in steps where plannedTotal > 0 {
                plannedShare[min(max(step.zone, 1), 5), default: 0] += step.seconds / plannedTotal
            }
            let matches = HistoricalPaceEstimator(durationEstimator: durationEstimator)
                .matches(for: workout, plannedShare: plannedShare, plannedTotal: plannedTotal, among: candidates, asOf: newest)
            for (observation, weight) in matches {
                let total = observation.zoneSeconds
                guard total > 0, weight > 0 else { continue }
                for zone in 1...5 {
                    mix[zone - 1] += weight * (observation.zones[zone]?.seconds ?? 0) / total
                }
                mixWeight += weight
                contributors.insert(observation.activityID)
            }
            if mixWeight > 0 { mix = mix.map { $0 / mixWeight } }
        }
        // One well-matched run of the same workout (weight about 3) counts three quarters; a loose match much less.
        let mixShare = mixWeight / (mixWeight + 1)

        // Layers 2 and 3: earlier steps of the same kind and zone, then of those the ones after the same zone.
        let newestStep = candidates.filter { !$0.steps.isEmpty }.map(\.start).max()
        var zoneSeconds = [Double](repeating: 0, count: 5)
        var noTarget: TimeInterval = 0
        previous = nil
        for (step, prior) in zip(steps, priors) {
            guard let prior else {
                noTarget += step.seconds
                previous = nil
                continue
            }
            let zone = min(max(step.zone, 1), 5)
            var split = zip(mix, prior).map { mixShare * $0 + (1 - mixShare) * $1 }
            if let newestStep {
                let same = stepEvidence(
                    for: step, zone: zone, previous: nil, among: candidates, asOf: newestStep, contributors: &contributors)
                split = Self.blend(same, into: split)
                if let previous {
                    let after = stepEvidence(
                        for: step, zone: zone, previous: previous, among: candidates, asOf: newestStep, contributors: &contributors)
                    split = Self.blend(after, into: split)
                }
            }
            for index in 0..<5 { zoneSeconds[index] += split[index] * step.seconds }
            previous = zone
        }
        return PlannedTimeInZones(
            zoneSeconds: zoneSeconds, noTargetSeconds: noTarget, isForecast: isForecast, activityCount: contributors.count)
    }

    /// The time at the start of a step in zone `to`, after one in zone `from`, that heart rate spends on its way: half a
    /// zone's passage still in `from`, a whole one in each zone in between, about ``riseSecondsPerZone`` a zone going up
    /// and ``fallSecondsPerZone`` coming down. Nothing when the zones are the same. In proportion shorter when it would
    /// take more than ``largestPassageShare`` of the step.
    static func passage(from: Int, to: Int, stepSeconds: TimeInterval) -> [(zone: Int, seconds: TimeInterval)] {
        guard from != to else { return [] }
        let rising = to > from
        let perZone = rising ? riseSecondsPerZone : fallSecondsPerZone
        let between = stride(from: from + (rising ? 1 : -1), to: to, by: rising ? 1 : -1)
        let passage = [(zone: from, seconds: perZone / 2)] + between.map { (zone: $0, seconds: perZone) }
        let total = passage.reduce(0) { $0 + $1.seconds }
        let scale = min(1, stepSeconds * largestPassageShare / total)
        return passage.map { (zone: $0.zone, seconds: $0.seconds * scale) }
    }

    /// Where the heart rate was in earlier steps like `step`: of its kind and target zone and, with `previous`, after a
    /// step of that zone. Each counts by its moving seconds, its age and how alike in length it is.
    private func stepEvidence(
        for step: PlannedStep, zone: Int, previous: Int?, among candidates: [PaceHistory.Observation], asOf newest: Date,
        contributors: inout Set<UUID>
    ) -> (split: [Double], seconds: Double) {
        var split = [Double](repeating: 0, count: 5)
        var seconds = 0.0
        for observation in candidates {
            let ageDays = max(0, newest.timeIntervalSince(observation.start) / 86_400)
            let recency = pow(0.5, ageDays / Self.zoneRecencyHalfLifeDays)
            for earlier in observation.steps where earlier.kind == step.kind && earlier.zone == zone {
                if let previous, earlier.previousZone != previous { continue }
                let total = earlier.zoneSeconds.values.reduce(0, +)
                guard total > 0 else { continue }
                let weight = recency * HistoricalPaceEstimator.similarity(step.seconds, earlier.elapsedSeconds)
                guard weight > 0 else { continue }
                for (earlierZone, zoneTime) in earlier.zoneSeconds where (1...5).contains(earlierZone) {
                    split[earlierZone - 1] += zoneTime * weight
                }
                seconds += total * weight
                contributors.insert(observation.activityID)
            }
        }
        return (seconds > 0 ? split.map { $0 / seconds } : split, seconds)
    }

    /// `evidence`'s split pulled towards `prior` by ``zonePriorSeconds``.
    private static func blend(_ evidence: (split: [Double], seconds: Double), into prior: [Double]) -> [Double] {
        guard evidence.seconds > 0 else { return prior }
        let share = evidence.seconds / (evidence.seconds + zonePriorSeconds)
        return zip(evidence.split, prior).map { share * $0 + (1 - share) * $1 }
    }
}
