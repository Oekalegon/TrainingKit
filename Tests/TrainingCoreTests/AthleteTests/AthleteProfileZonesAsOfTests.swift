import Foundation
import Testing
@testable import TrainingCore

@Suite("Heart-rate zones as of a date (IOS-122)")
struct AthleteProfileZonesAsOfTests {
    private func day(_ month: Int, _ day: Int, hour: Int = 12) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
    }

    private func settings(on date: Date, max: Double) -> HeartRateZoneSettings {
        HeartRateZoneSettings(effectiveDate: date, restingHeartRateBPM: 50, maxHeartRateBPM: max, maxHeartRateSource: .manual)
    }

    @Test("before, on and after a change")
    func aroundAChange() {
        // Fixture: resting 50, max 190 from the beginning of time.
        let athlete = AthleteProfile.fixture().recordingHeartRateSettings(settings(on: day(6, 10), max: 180))

        #expect(athlete.heartRateZoneModel(asOf: day(6, 9, hour: 23))?.maxHeartRateBPM == 190)
        // The change takes effect from the start of its day.
        #expect(athlete.heartRateZoneModel(asOf: day(6, 10, hour: 0))?.maxHeartRateBPM == 180)
        #expect(athlete.heartRateZoneModel(asOf: day(6, 11))?.maxHeartRateBPM == 180)
    }

    @Test("an old activity keeps its zone bpm range after zones change later")
    func oldActivityKeepsItsZones() throws {
        let athlete = AthleteProfile.fixture().recordingHeartRateSettings(settings(on: day(6, 10), max: 180))

        let old = try #require(athlete.heartRateZoneModel(asOf: day(5, 1)))
        let now = try #require(athlete.heartRateZoneModel(asOf: day(7, 1)))

        #expect(try #require(old.zoneBPMRange(5)).upperBound == 190)
        #expect(try #require(now.zoneBPMRange(5)).upperBound == 180)
        // 175 bpm is zone 5's lower part today but zone 4 for the old activity (190 max: 4 spans 162–176).
        #expect(old.zone(forBPM: 175) == 4)
        #expect(now.zone(forBPM: 175) == 5)
    }

    @Test("a date before the first entry uses the earliest known zones")
    func beforeTheFirstEntry() {
        let athlete = AthleteProfile.fixture().recordingHeartRateSettings(settings(on: day(6, 10), max: 180))
        var history = athlete
        history.heartRateZoneHistory.removeAll { $0.effectiveDate == .distantPast }

        #expect(history.heartRateZoneModel(asOf: day(1, 1))?.maxHeartRateBPM == 180)
    }

    @Test("no history gives no model")
    func noHistory() {
        var athlete = AthleteProfile.fixture()
        athlete.heartRateZoneHistory = []

        #expect(athlete.heartRateZoneModel(asOf: day(6, 1)) == nil)
    }

    @Test("several changes each apply to their own stretch of dates, whatever the stored order")
    func severalChanges() {
        var athlete = AthleteProfile.fixture()
        athlete = athlete.recordingHeartRateSettings(settings(on: day(3, 1), max: 185))
        athlete = athlete.recordingHeartRateSettings(settings(on: day(9, 1), max: 175))
        athlete = athlete.recordingHeartRateSettings(settings(on: day(6, 1), max: 180))
        athlete.heartRateZoneHistory.reverse()

        #expect(athlete.heartRateZoneModel(asOf: day(2, 1))?.maxHeartRateBPM == 190)
        #expect(athlete.heartRateZoneModel(asOf: day(4, 1))?.maxHeartRateBPM == 185)
        #expect(athlete.heartRateZoneModel(asOf: day(7, 1))?.maxHeartRateBPM == 180)
        #expect(athlete.heartRateZoneModel(asOf: day(12, 1))?.maxHeartRateBPM == 175)
    }

    @Test("a zone method change is part of the history too")
    func zoneMethodChange() {
        let athlete = AthleteProfile.fixture().recordingHeartRateSettings(
            HeartRateZoneSettings(
                effectiveDate: day(6, 10), restingHeartRateBPM: 50, maxHeartRateBPM: 190,
                lactateThresholdHeartRateBPM: 170, zoneMethod: .lactateThreshold
            )
        )

        #expect(athlete.heartRateZoneModel(asOf: day(6, 1))?.method == .karvonen)
        #expect(athlete.heartRateZoneModel(asOf: day(6, 20))?.method == .lactateThreshold)
    }

    @Test("zone(forBPM:) buckets like time in zone: boundaries go up, extremes clamp, unresolved is nil")
    func zoneForBPM() throws {
        let model = HeartRateZoneModel(restingHeartRateBPM: 50, maxHeartRateBPM: 190)  // zone 1 starts at 120
        #expect(model.zone(forBPM: 100) == 0)
        #expect(model.zone(forBPM: 120) == 1)
        #expect(model.zone(forBPM: 134) == 2)  // 0.60 of reserve is 134 bpm
        #expect(model.zone(forBPM: 250) == 5)

        let noThreshold = HeartRateZoneModel(restingHeartRateBPM: 50, maxHeartRateBPM: 190, method: .lactateThreshold)
        #expect(noThreshold.zone(forBPM: 150) == nil)
    }

    @Test("zone(forBPM:) follows each zone method, with a boundary belonging to the zone above",
          arguments: [HeartRateZoneMethod.karvonen, .percentageOfMaxHeartRate, .lactateThreshold])
    func zoneForBPMPerMethod(method: HeartRateZoneMethod) throws {
        let model = HeartRateZoneModel(restingHeartRateBPM: 50, maxHeartRateBPM: 190, lactateThresholdHeartRateBPM: 170, method: method)
        for zone in 1...5 {
            let range = try #require(model.zoneBPMRange(zone))
            #expect(model.zone(forBPM: range.lowerBound + 0.001) == zone)
            if zone > 1 { #expect(model.zone(forBPM: range.lowerBound) == zone) }
        }
        #expect(model.zone(forBPM: .nan) == 0)
    }

    @Test("the entry takes effect from the start of the athlete's own day")
    func nonUTCDay() {
        let athlete = AthleteProfile.fixture(timeZoneIdentifier: "Pacific/Auckland")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Pacific/Auckland")!
        let changeDay = calendar.date(from: DateComponents(year: 2026, month: 6, day: 10, hour: 15))!
        let updated = athlete.recordingHeartRateSettings(settings(on: changeDay, max: 180))
        let before = calendar.date(from: DateComponents(year: 2026, month: 6, day: 9, hour: 23))!
        let morning = calendar.date(from: DateComponents(year: 2026, month: 6, day: 10, hour: 1))!

        #expect(updated.heartRateZoneModel(asOf: before)?.maxHeartRateBPM == 190)
        #expect(updated.heartRateZoneModel(asOf: morning)?.maxHeartRateBPM == 180)
    }
}
