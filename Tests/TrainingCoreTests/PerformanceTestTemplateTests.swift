import Foundation
import Testing
@testable import TrainingCore

/// The performance test templates (TRN-54).
struct PerformanceTestTemplateTests {
    private let tests: [(WorkoutTemplate, WorkoutPurpose)] = [
        (BuiltInWorkoutTemplates.climbTimeTrial, .climbTimeTrial),
        (BuiltInWorkoutTemplates.timeTrial3K, .timeTrial3K),
        (BuiltInWorkoutTemplates.timeTrial5K, .timeTrial5K),
        (BuiltInWorkoutTemplates.driftRun, .driftRun),
    ]

    @Test func instantiatesWithItsPurposeAndIsKeptAsATest() throws {
        for (template, purpose) in tests {
            #expect(BuiltInWorkoutTemplates.all.contains(template))
            #expect(template.kind == .test)
            #expect(try template.instantiate().purpose == purpose)
        }
    }

    @Test func builtInIDsAreUnique() {
        let ids = BuiltInWorkoutTemplates.all.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test func theClimbIsTimedByHand() throws {
        let workout = try BuiltInWorkoutTemplates.climbTimeTrial.instantiate()
        #expect(workout.blocks.flatMap(\.steps).map(\.goal) == [.open, .open, .open])
    }

    @Test func theDriftRunsSteadyDurationCanBeChanged() throws {
        let workout = try BuiltInWorkoutTemplates.driftRun.instantiate(values: ["duration": 90 * 60])
        #expect(workout.blocks.last?.steps.first?.goal == .time(90 * 60))
    }

    @Test func aPurposeFromALaterVersionReadsAsGeneral() throws {
        let decoded = try JSONDecoder().decode([WorkoutPurpose].self, from: Data(#"["somethingNew","driftRun"]"#.utf8))
        #expect(decoded == [.general, .driftRun])
    }

    @Test func noHeartRateSettingIsMeasuredFromThem() throws {
        for (template, _) in tests {
            let activity = Activity(source: .healthKit(UUID()), sport: .running, start: Date(timeIntervalSince1970: 0), duration: 3600)
            #expect(try FieldTestMeasurer().measure(activity, workout: template.instantiate(), settings: nil) == nil)
        }
    }

    @Test func aPlanNeverFillsASessionWithATest() {
        let athlete = AthleteProfile(
            sex: .male, paceModel: PaceModel(thresholdPaceSecondsPerKilometer: 300), timeZone: TimeZone(identifier: "UTC")!,
            heartRateZoneHistory: [HeartRateZoneSettings(effectiveDate: .distantPast, restingHeartRateBPM: 50, maxHeartRateBPM: 190)]
        )
        let prepared = TemplateFitter.prepare(BuiltInWorkoutTemplates.all, athlete: athlete)
        #expect(!prepared.isEmpty)
        #expect(prepared.allSatisfy { $0.template.purpose == .general })
    }
}
