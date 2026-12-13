import Foundation
import Testing
@testable import TrainingCore

@Suite("PlannedIntensityClassifier.plannedTimeInZones")
struct PlannedTimeInZonesTests {
    private let classifier = PlannedIntensityClassifier()
    private let athlete = AthleteProfile.fixture()

    private func step(_ kind: StepKind, minutes: Double, target: IntensityTarget?) -> WorkoutStep {
        WorkoutStep(kind: kind, goal: .time(minutes * 60), target: target)
    }

    @Test("zone targets count in their zone, repetitions unfolded, warm-up and cool-down uncapped")
    func zoneTargets() {
        let workout = StructuredWorkout(name: "Intervals", sport: .running, blocks: [
            WorkoutBlock(steps: [step(.warmup, minutes: 10, target: .heartRateZone(3))]),
            WorkoutBlock(steps: [
                step(.work, minutes: 4, target: .heartRateZone(5)), step(.recovery, minutes: 2, target: .heartRateZone(1)),
            ], repetitions: 3),
            WorkoutBlock(steps: [step(.cooldown, minutes: 5, target: .heartRateZone(2))]),
        ])
        let zones = classifier.plannedTimeInZones(workout, athlete: athlete)
        #expect(zones.zoneSeconds == [360, 300, 600, 0, 720])
        #expect(zones.noTargetSeconds == 0)
        #expect(!zones.isForecast)
        #expect(zones.hasTargets)
        #expect(zones.totalSeconds == 1980)
        #expect(zones.seconds(inZone: 5) == 720)
        #expect(zones.seconds(inZone: 6) == 0)
    }

    @Test("a step without a readable target counts under no target, not in its kind's default zone")
    func noTarget() {
        let workout = StructuredWorkout(name: "Mixed", sport: .running, blocks: [
            WorkoutBlock(steps: [
                step(.warmup, minutes: 10, target: nil),
                step(.work, minutes: 20, target: .power(200...250)),
                step(.work, minutes: 15, target: .heartRateZone(4)),
            ]),
        ])
        let zones = classifier.plannedTimeInZones(workout, athlete: athlete)
        #expect(zones.noTargetSeconds == 1800)
        #expect(zones.seconds(inZone: 4) == 900)
        #expect(zones.zoneSeconds.reduce(0, +) == 900)
    }

    @Test("without any target there is nothing by zone")
    func withoutTargets() {
        let workout = StructuredWorkout(name: "Easy", sport: .running, blocks: [
            WorkoutBlock(steps: [step(.work, minutes: 30, target: nil)]),
        ])
        let zones = classifier.plannedTimeInZones(workout, athlete: athlete)
        #expect(!zones.hasTargets)
        #expect(zones.noTargetSeconds == 1800)
    }

    @Test("a distance or open step makes the time a forecast, and a pace target lands in a zone")
    func forecastAndPace() {
        let workout = StructuredWorkout(name: "Reps", sport: .running, blocks: [
            WorkoutBlock(steps: [WorkoutStep(kind: .work, goal: .distance(1000), target: .pace(230...250))], repetitions: 4),
            WorkoutBlock(steps: [WorkoutStep(kind: .cooldown, goal: .open, target: nil)]),
        ])
        let zones = classifier.plannedTimeInZones(workout, athlete: athlete)
        #expect(zones.isForecast)
        #expect(zones.hasTargets)
        #expect(zones.zoneSeconds.filter { $0 > 0 }.count == 1)
        #expect(zones.noTargetSeconds > 0)
    }
}
