#if canImport(HealthKit)
import HealthKit
import Foundation
import Testing
@testable import TrainingHealthKit
import TrainingCore

@Suite("HealthKit mapping")
struct HealthKitMappingTests {
    // MARK: - Sport

    @Test("common HealthKit activity types map to their direct Sport case")
    func sportDirectMappings() {
        #expect(Sport(healthKitActivityType: .running) == .running)
        #expect(Sport(healthKitActivityType: .cycling) == .cycling)
        #expect(Sport(healthKitActivityType: .swimming) == .swimming)
        #expect(Sport(healthKitActivityType: .traditionalStrengthTraining) == .strength)
        #expect(Sport(healthKitActivityType: .functionalStrengthTraining) == .strength)
        #expect(Sport(healthKitActivityType: .walking) == .walking)
        #expect(Sport(healthKitActivityType: .rowing) == .rowing)
        #expect(Sport(healthKitActivityType: .hiking) == .hiking)
        #expect(Sport(healthKitActivityType: .coreTraining) == .coreStrengthTraining)
    }

    @Test("an unmapped activity type falls back to .other, labeled with its raw value")
    func sportFallsBackToOther() {
        let sport = Sport(healthKitActivityType: .yoga)

        guard case .other(let label) = sport else {
            Issue.record("expected .other, got \(sport)")
            return
        }
        #expect(label.contains("\(HKWorkoutActivityType.yoga.rawValue)"))
    }

    // MARK: - Weather

    @Test("weather metadata maps to Celsius, a humidity fraction and a condition")
    func weatherMapping() {
        let weather = Weather(healthKitMetadata: [
            HKMetadataKeyWeatherTemperature: HKQuantity(unit: .degreeFahrenheit(), doubleValue: 50),
            HKMetadataKeyWeatherHumidity: HKQuantity(unit: .percent(), doubleValue: 83),
            HKMetadataKeyWeatherCondition: NSNumber(value: HKWeatherCondition.partlyCloudy.rawValue),
        ])

        #expect(abs((weather.temperatureCelsius ?? 0) - 10) < 1e-9)
        #expect(abs((weather.humidity ?? 0) - 0.83) < 1e-9)
        #expect(weather.condition == .partlyCloudy)
        #expect(Weather(healthKitMetadata: nil).isEmpty)
    }

    @Test("a humidity written as a percentage is scaled down, and a temperature that isn't a number dropped")
    func weatherOddValues() {
        let weather = Weather(healthKitMetadata: [
            HKMetadataKeyWeatherTemperature: HKQuantity(unit: .degreeCelsius(), doubleValue: .infinity),
            HKMetadataKeyWeatherHumidity: HKQuantity(unit: .percent(), doubleValue: 8300),
        ])

        #expect(weather.temperatureCelsius == nil)
        #expect(abs((weather.humidity ?? 0) - 0.83) < 1e-9)
    }

    // MARK: - Heart rate sensor

    @Test("a sample's device and source map to a heart-rate sensor, blanks as absent")
    func heartRateSensorMapping() {
        let device = HKDevice(
            name: "COROS HEART RATE 75C313", manufacturer: "COROS", model: "COROS HR31",
            hardwareVersion: " ", firmwareVersion: "1.2", softwareVersion: nil,
            localIdentifier: nil, udiDeviceIdentifier: nil
        )
        #expect(
            HeartRateSensor(healthKitDevice: device, sourceName: "Bluetooth Device") == HeartRateSensor(
                name: "COROS HEART RATE 75C313", manufacturer: "COROS", model: "COROS HR31",
                firmwareVersion: "1.2", sourceName: "Bluetooth Device"
            )
        )
        #expect(HeartRateSensor(healthKitDevice: nil, sourceName: "").isEmpty)
    }

    // MARK: - BiologicalSex

    @Test("male and female map directly; notSet and other map to .unspecified")
    func biologicalSexMappings() {
        #expect(BiologicalSex(healthKitBiologicalSex: .male) == .male)
        #expect(BiologicalSex(healthKitBiologicalSex: .female) == .female)
        #expect(BiologicalSex(healthKitBiologicalSex: .notSet) == .unspecified)
        #expect(BiologicalSex(healthKitBiologicalSex: .other) == .unspecified)
    }

    // MARK: - HeartRateSample

    @Test("a heart-rate quantity sample maps to bpm at its start date")
    func heartRateSampleMapping() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let end = start.addingTimeInterval(1)
        let quantity = HKQuantity(unit: HeartRateSample.heartRateUnit, doubleValue: 142)
        let hkSample = HKQuantitySample(type: HKQuantityType(.heartRate), quantity: quantity, start: start, end: end)

        let sample = HeartRateSample(healthKitQuantitySample: hkSample)

        #expect(sample.time == start)
        #expect(abs(sample.bpm - 142) < 1e-9)
    }

    // MARK: - Activity

    @Test("a workout maps to an Activity keyed by its UUID, with distance and heart rate carried over")
    func activityMapping() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let end = start.addingTimeInterval(1800)
        let workout = HKWorkout(
            activityType: .running,
            start: start,
            end: end,
            duration: 1800,
            totalEnergyBurned: nil,
            totalDistance: HKQuantity(unit: .meter(), doubleValue: 5000),
            metadata: nil
        )
        let heartRate = [HeartRateSample(time: start, bpm: 140)]

        let activity = Activity(healthKitWorkout: workout, heartRate: heartRate)

        #expect(activity.source == .healthKit(workout.uuid))
        #expect(activity.sport == .running)
        #expect(activity.start == start)
        #expect(activity.duration == 1800)
        #expect(activity.distanceMeters == 5000)
        #expect(activity.heartRate == heartRate)
        #expect(activity.perceivedExertion == nil)
    }

    @Test("the scheduled plan id the importer read is carried onto the activity (MVP2-120)")
    func activityMappingCarriesScheduledPlanID() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let workout = HKWorkout(activityType: .running, start: start, end: start.addingTimeInterval(1800))
        let planID = UUID()

        #expect(Activity(healthKitWorkout: workout, heartRate: [], scheduledPlanID: planID).scheduledPlanID == planID)
        #expect(Activity(healthKitWorkout: workout, heartRate: []).scheduledPlanID == nil)
    }

    @Test("the battery levels the watch app wrote into the workout are carried onto the activity (WATCH-119)")
    func activityMappingCarriesBattery() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let workout = HKWorkout(
            activityType: .running, start: start, end: start.addingTimeInterval(3600), duration: 3600,
            totalEnergyBurned: nil, totalDistance: nil,
            metadata: ["TrainingAppBatteryStart": 0.9, "TrainingAppBatteryEnd": 0.78])
        let activity = Activity(healthKitWorkout: workout, heartRate: [])
        #expect(activity.batteryStart == 0.9)
        #expect(activity.batteryEnd == 0.78)

        let none = HKWorkout(activityType: .running, start: start, end: start.addingTimeInterval(1800))
        #expect(Activity(healthKitWorkout: none, heartRate: []).batteryStart == nil)
        let nonsense = HKWorkout(
            activityType: .running, start: start, end: start.addingTimeInterval(1800), duration: 1800,
            totalEnergyBurned: nil, totalDistance: nil, metadata: ["TrainingAppBatteryStart": 7.0])
        #expect(Activity(healthKitWorkout: nonsense, heartRate: []).batteryStart == nil)
    }

    @Test("a workout with no distance maps to a nil distanceMeters, not 0")
    func activityMappingNoDistance() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let workout = HKWorkout(activityType: .traditionalStrengthTraining, start: start, end: start.addingTimeInterval(1800))

        let activity = Activity(healthKitWorkout: workout, heartRate: [])

        #expect(activity.distanceMeters == nil)
    }

    @Test("omitting existingID uses the workout's uuid, so every device agrees on the id")
    func activityMappingWithoutExistingIDUsesWorkoutUUID() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let workout = HKWorkout(activityType: .running, start: start, end: start.addingTimeInterval(1800))

        let first = Activity(healthKitWorkout: workout, heartRate: [])
        let second = Activity(healthKitWorkout: workout, heartRate: [])

        #expect(first.id == workout.uuid)
        #expect(first.id == second.id)
    }

    @Test("passing existingID reuses it, so a re-imported workout replaces rather than duplicates")
    func activityMappingWithExistingIDReusesIt() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let workout = HKWorkout(activityType: .running, start: start, end: start.addingTimeInterval(1800))
        let existingID = UUID()

        let activity = Activity(healthKitWorkout: workout, heartRate: [], existingID: existingID)

        #expect(activity.id == existingID)
        #expect(activity.source == .healthKit(workout.uuid))
    }
}
#endif

#if canImport(HealthKit)
@Suite("HealthKit workout steps (MVP2-146)")
struct HealthKitWorkoutStepTests {
    private let start = Date(timeIntervalSince1970: 1_699_920_000)

    private func activity(
        metadata: [String: Any]?, end: Date? = Date(timeIntervalSince1970: 1_699_920_300)
    ) -> HKWorkoutActivity {
        HKWorkoutActivity(workoutConfiguration: HKWorkoutConfiguration(), start: start, end: end, metadata: metadata)
    }

    @Test("a workout activity with the Watch's key path becomes a step with its position, times, goal flag and elevation")
    func stepFromActivity() throws {
        let step = try #require(ActivityStep(healthKitActivity: activity(metadata: [
            "WOIntervalStepKeyPath": "2.3.1",
            "WOIntervalStepSuccessful": NSNumber(value: true),
            HKMetadataKeyElevationAscended: HKQuantity(unit: .meter(), doubleValue: 12.5),
        ])))

        #expect(step.block == 2 && step.repetition == 3 && step.step == 1)
        #expect(step.start == start)
        #expect(step.end == Date(timeIntervalSince1970: 1_699_920_300))
        #expect(step.wasGoalMet == true)
        #expect(step.elevationAscendedMeters == 12.5)
        // No statistics were recorded for this activity, so no distance or heart rate, and no pace.
        #expect(step.distanceMeters == nil)
        #expect(step.averageHeartRateBPM == nil)
        #expect(step.averagePaceSecondsPerKilometer == nil)
    }

    @Test("a step the Watch didn't flag as successful has no goal flag, as the cool-down doesn't")
    func goalFlagAbsent() throws {
        let step = try #require(ActivityStep(healthKitActivity: activity(metadata: ["WOIntervalStepKeyPath": "4.0.0"])))

        #expect(step.wasGoalMet == nil)
    }

    @Test("a workout activity that isn't a plan step, has an unreadable key path, or hasn't ended is not a step")
    func notAStep() {
        #expect(ActivityStep(healthKitActivity: activity(metadata: nil)) == nil)
        #expect(ActivityStep(healthKitActivity: activity(metadata: ["WOIntervalStepKeyPath": "x"])) == nil)
        #expect(ActivityStep(healthKitActivity: activity(metadata: ["WOIntervalStepKeyPath": "0.0.0"], end: nil)) == nil)
    }

    @Test("the read types include the distance types a step's summary needs, and the speed types of the pace chart")
    func readTypesIncludeDistanceAndSpeed() {
        let readTypes = HealthKitAuthorization.readTypes
        #expect(readTypes.contains(HKQuantityType(.distanceWalkingRunning)))
        #expect(readTypes.contains(HKQuantityType(.distanceCycling)))
        #expect(readTypes.contains(HKQuantityType(.heartRate)))
        #expect(readTypes.contains(HKQuantityType(.runningSpeed)))
        #expect(readTypes.contains(HKQuantityType(.cyclingSpeed)))
    }

    @Test("an activity made from a workout carries the speed it is given, and none by default (MVP2-146)")
    func activityCarriesSpeed() {
        let workout = HKWorkout(activityType: .running, start: start, end: start.addingTimeInterval(600))
        let speed = [SpeedSample(time: start, metersPerSecond: 3)]

        #expect(Activity(healthKitWorkout: workout, heartRate: [], speed: speed).speed == speed)
        #expect(Activity(healthKitWorkout: workout, heartRate: []).speed.isEmpty)
    }
}
#endif
