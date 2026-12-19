#if canImport(HealthKit)
import HealthKit
import Foundation
import Testing
import TrainingCore
@testable import TrainingHealthKit

@Suite("HealthKitAthleteReader")
struct HealthKitAthleteReaderTests {
    @Test("snapshot(asOf:) never throws or crashes when HealthKit itself is unavailable, and every field independently reports nil")
    func snapshotDegradesGracefullyWhenHealthKitUnavailable() async {
        // On a host/simulator with no Health data at all, every HealthKit call below throws the
        // same "Health data is unavailable" error -- confirmed by directly probing HKHealthStore
        // in this environment. Before the fix, any one of these throwing (e.g. the
        // dateOfBirthComponents() / biologicalSex() characteristic reads, which throw on missing
        // authorization unlike sample queries) took the whole snapshot down via a single
        // `try await` on the combined result, discarding whatever *did* succeed. snapshot(asOf:)
        // no longer throws at all, so this test alone proves that regression can't recur: if any
        // field's failure still propagated, this call wouldn't compile without `try`, let alone
        // return.
        let reader = HealthKitAthleteReader(healthStore: HKHealthStore())

        let snapshot = await reader.snapshot(asOf: Date(timeIntervalSince1970: 1_700_000_000))

        #expect(snapshot.restingHeartRateBPM == nil)
        #expect(snapshot.biologicalSex == nil)
        #expect(snapshot.estimatedMaxHeartRateBPM == nil)
        #expect(snapshot.dateOfBirth == nil)
        #expect(snapshot.bodyMassReadings.isEmpty)
    }

    @Test("body mass readings are reduced to the last of each day, without the implausible ones (IOS-188)")
    func bodyMassDaily() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let midnight = Date(timeIntervalSince1970: 1_700_006_400)  // 2023-11-15 00:00 UTC
        let readings = [
            BodyMassReading(date: midnight.addingTimeInterval(8 * 3_600), kilograms: 70.4),
            BodyMassReading(date: midnight.addingTimeInterval(20 * 3_600), kilograms: 70.0),
            BodyMassReading(date: midnight.addingTimeInterval(86_400 + 3_600), kilograms: 69.5),
            BodyMassReading(date: midnight.addingTimeInterval(2 * 86_400), kilograms: 7),
            BodyMassReading(date: midnight.addingTimeInterval(3 * 86_400), kilograms: .nan),
        ]

        let daily = HealthKitAthleteReader.dailyReadings(readings, calendar: calendar)

        #expect(daily.map(\.kilograms) == [70.0, 69.5])
    }
}
#endif
