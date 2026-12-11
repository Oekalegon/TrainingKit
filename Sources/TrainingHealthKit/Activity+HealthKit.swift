import TrainingCore

#if canImport(HealthKit)
import HealthKit

extension Activity {
    /// Creates a completed activity from an `HKWorkout` and its heart-rate samples.
    ///
    /// Distance is mapped when the workout reports one, and speed when the caller passes it (MVP2-146);
    /// ``HealthKitActivityImporter`` sets elevation, cadence and running dynamics afterwards (IOS-127). Geographic bounds come from the workout's route, which
    /// ``HealthKitActivityImporter`` reads and sets afterwards when it has a `RouteStore` (MAC-108). `perceivedExertion` is never set here; HealthKit
    /// doesn't report an RPE-equivalent, so it stays available for the user to enter by hand.
    ///
    /// - Parameters:
    ///   - workout: The HealthKit workout to import.
    ///   - heartRate: This workout's heart-rate samples, already scoped to its time range.
    ///   - speed: This workout's speed samples (MVP2-146), already scoped to its time range and
    ///     averaged into windows (see `HealthKitActivityImporter`); empty for a sport that records none.
    ///   - existingID: The `id` of the `Activity` already stored for this workout's source, if
    ///     this is a re-import rather than the first import of it. `Activity.source` is the stable
    ///     dedupe key across re-imports, but `ActivityStore.upsert(_:)` matches by `id`. Without
    ///     one the activity's `id` is the workout's own uuid, so every device that imports the
    ///     workout agrees on it and a synced plan's `completedActivityID` means the same activity
    ///     everywhere (MVP2-134), and a re-import updates the same row. Pass the stored id for an
    ///     activity imported before ids were derived this way (it has a random one); passing `nil`
    ///     there would make a *second* row for the workout.
    ///   - scheduledPlanID: The id of the `WorkoutPlan` the workout was started from, if any (see
    ///     `Activity.scheduledPlanID`); `HealthKitActivityImporter` reads it from WorkoutKit.
    ///   - heartRateSensors: The devices that supplied the heart rate, see
    ///     `Activity.heartRateSensors`; `nil` when there are no samples.
    ///
    /// The workout's own `workoutActivities` that are steps of a plan become ``Activity/steps`` (MVP2-146),
    /// in the order they were performed.
    public init(
        healthKitWorkout workout: HKWorkout,
        heartRate: [HeartRateSample],
        speed: [SpeedSample] = [],
        existingID: UUID? = nil,
        scheduledPlanID: UUID? = nil,
        heartRateSensors: [HeartRateSensor]? = nil
    ) {
        self.init(
            id: existingID ?? workout.uuid,
            source: .healthKit(workout.uuid),
            sport: Sport(healthKitActivityType: workout.workoutActivityType),
            venue: Venue(healthKitWorkout: workout),
            start: workout.startDate,
            duration: workout.duration,
            distanceMeters: workout.totalDistance?.doubleValue(for: .meter()),
            heartRate: heartRate,
            speed: speed,
            scheduledPlanID: scheduledPlanID,
            steps: workout.workoutActivities.compactMap(ActivityStep.init(healthKitActivity:)).sorted { $0.start < $1.start },
            batteryStart: Self.batteryLevel(in: workout, key: Self.batteryStartKey),
            batteryEnd: Self.batteryLevel(in: workout, key: Self.batteryEndKey),
            weather: Weather(healthKitMetadata: workout.metadata),
            heartRateSensors: heartRateSensors
        )
    }
}

extension Activity {
    /// The metadata keys the TrainingApp watch app writes the battery level into (WATCH-119); the same
    /// strings as `WorkoutMetadata.batteryStart` and `batteryEnd` in TrainingWatchKit, which this package
    /// can't import.
    static let batteryStartKey = "TrainingAppBatteryStart"
    static let batteryEndKey = "TrainingAppBatteryEnd"

    /// A battery level from `workout`'s metadata, when it is a number from 0 to 1.
    static func batteryLevel(in workout: HKWorkout, key: String) -> Double? {
        guard let level = (workout.metadata?[key] as? NSNumber)?.doubleValue, (0...1).contains(level) else { return nil }
        return level
    }
}

extension Venue {
    /// The venue HealthKit records for `workout` in its `HKMetadataKeyIndoorWorkout` metadata, or
    /// `nil` when the workout doesn't say. HealthKit only knows indoors versus outdoors, so there's no
    /// surface.
    init?(healthKitWorkout workout: HKWorkout) {
        guard let indoor = workout.metadata?[HKMetadataKeyIndoorWorkout] as? Bool else { return nil }
        self = indoor ? .indoor(nil) : .outdoor(nil)
    }
}
#endif
