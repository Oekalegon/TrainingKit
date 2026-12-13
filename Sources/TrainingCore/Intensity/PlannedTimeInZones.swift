import Foundation

/// How long a planned workout is expected to spend in each heart-rate zone, from its steps (TrainingApp IOS-168): each
/// step counts in the zone ``PlannedIntensityClassifier`` reads its target as, with the athlete's current zones and pace
/// model, since the workout is still to come.
public struct PlannedTimeInZones: Equatable, Sendable {
    /// Seconds in zones 1 to 5, in that order.
    public let zoneSeconds: [TimeInterval]
    /// Seconds in steps without a target the classifier can read: none, power or phase intensity. Not put in a zone.
    public let noTargetSeconds: TimeInterval
    /// Whether any of the time is a forecast: a step ended by a distance, or by the athlete, lasts as long as their
    /// pace makes it (``WorkoutDurationEstimator``).
    public let isForecast: Bool
    /// How many earlier activities the split was learned from
    /// (``PlannedIntensityClassifier/expectedTimeInZones(_:athlete:paceHistory:before:excluding:)``); 0 when it
    /// comes from the steps alone.
    public let activityCount: Int

    public init(zoneSeconds: [TimeInterval], noTargetSeconds: TimeInterval, isForecast: Bool, activityCount: Int = 0) {
        self.zoneSeconds = zoneSeconds
        self.noTargetSeconds = noTargetSeconds
        self.isForecast = isForecast
        self.activityCount = activityCount
    }

    /// All of the workout's expected time.
    public var totalSeconds: TimeInterval { zoneSeconds.reduce(0, +) + noTargetSeconds }

    /// Whether any step has a target: without one there is nothing to show by zone.
    public var hasTargets: Bool { zoneSeconds.contains { $0 > 0 } }

    /// The seconds in `zone` (1 to 5); 0 for another number.
    public func seconds(inZone zone: Int) -> TimeInterval {
        (1...5).contains(zone) ? zoneSeconds[zone - 1] : 0
    }
}

extension PlannedIntensityClassifier {
    /// The expected time in each zone of `workout` for `athlete`.
    ///
    /// A step counts in the zone its target resolves to, as when the workout is classified: a zone target in that zone, a
    /// heart-rate range by its middle in the athlete's current zones, a pace target in the zone whose pace is nearest, an
    /// RPE by its scale. Unlike the classification, a warm-up or cool-down isn't capped at zone 2: the time is where the
    /// step aims. A step whose target can't be read (none, power, phase intensity, or a heart-rate range without zone
    /// settings) counts under ``PlannedTimeInZones/noTargetSeconds`` rather than in the zone assumed for its kind.
    public func plannedTimeInZones(_ workout: StructuredWorkout, athlete: AthleteProfile) -> PlannedTimeInZones {
        var zones = [TimeInterval](repeating: 0, count: 5)
        var noTarget: TimeInterval = 0
        var isForecast = false
        for step in plannedSteps(workout, athlete: athlete) {
            if !step.hasFixedDuration { isForecast = true }
            if step.isExplicit {
                zones[min(max(step.zone, 1), 5) - 1] += step.seconds
            } else {
                noTarget += step.seconds
            }
        }
        return PlannedTimeInZones(zoneSeconds: zones, noTargetSeconds: noTarget, isForecast: isForecast)
    }
}
