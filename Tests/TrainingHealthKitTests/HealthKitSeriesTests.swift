import Foundation
import Testing
import TrainingCore
@testable import TrainingHealthKit

#if canImport(HealthKit)
import HealthKit

@Suite("HealthKit series")
struct HealthKitSeriesTests {
    @Test("a window's step rate is over the time steps were counted, and too little time gives none")
    func stepRate() {
        #expect(HealthKitSeriesReader.stepsPerMinute(steps: 28, seconds: 10) == 168)
        #expect(HealthKitSeriesReader.stepsPerMinute(steps: 14, seconds: 5) == 168)
        #expect(HealthKitSeriesReader.stepsPerMinute(steps: 28, seconds: 12) == 168)
        #expect(HealthKitSeriesReader.stepsPerMinute(steps: 4, seconds: 1) == nil)
        #expect(HealthKitSeriesReader.stepsPerMinute(steps: 0, seconds: 10) == nil)
    }

    @Test("the device's ascent and descent come from the workout's metadata")
    func recordedElevation() {
        let metadata: [String: Any] = [HKMetadataKeyElevationAscended: HKQuantity(unit: .meterUnit(with: .centi), doubleValue: 4_200)]
        #expect(RecordedElevation(healthKitMetadata: metadata) == RecordedElevation(gainMeters: 42, lossMeters: nil))
        #expect(RecordedElevation(healthKitMetadata: [:]) == nil)
        #expect(RecordedElevation(healthKitMetadata: nil) == nil)
    }

    @Test("the series types are requested and checked")
    func readTypes() {
        #expect(HealthKitSeriesReader.accessCheckTypes.isSubset(of: HealthKitAuthorization.readTypes))
        #expect(HealthKitAuthorization.readTypes.contains(HKQuantityType(.stepCount)))
        #expect(HealthKitAuthorization.readTypes.contains(HKQuantityType(.cyclingCadence)))
    }

    @Test("the running dynamics types are requested, checked, and kept apart from the cadence types (IOS-129)")
    func runningDynamicsTypes() {
        let types: Set<HKObjectType> = [
            HKQuantityType(.runningVerticalOscillation), HKQuantityType(.runningGroundContactTime),
            HKQuantityType(.runningStrideLength),
        ]
        #expect(types.isSubset(of: HealthKitAuthorization.readTypes))
        #expect(HealthKitSeriesReader.runningDynamicsTypes == types)
        #expect(types.isSubset(of: HealthKitSeriesReader.accessCheckTypes))
        #expect(HealthKitSeriesReader.cadenceTypes.isDisjoint(with: types))
    }
}
#endif
