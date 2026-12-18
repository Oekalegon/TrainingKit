import Foundation
import Testing
@testable import TrainingCore

@Suite("Power zones (IOS-180)")
struct PowerZoneTests {
    private func day(_ month: Int, _ dayOfMonth: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: 2026, month: month, day: dayOfMonth, hour: 12))!
    }

    @Test("running uses Stryd's five zones as fractions of the threshold")
    func runningZones() throws {
        let model = try #require(PowerZoneModel(thresholdWatts: 250, scheme: .running))

        #expect(model.zones.count == 5)
        #expect(model.zones.map(\.name) == ["Easy", "Moderate", "Threshold", "Interval", "Repetition"])
        #expect(model.zones[1].lowerWatts == 200)
        #expect(model.zones[2].lowerWatts == 225)
        #expect(model.zones[3].lowerWatts == 250)
        #expect(model.zones[4].lowerWatts == 287.5)
        #expect(model.zones[0].upperWatts == 200)
        #expect(model.zones[4].upperWatts == nil)
    }

    @Test("cycling uses Coggan's seven zones")
    func cyclingZones() throws {
        let model = try #require(PowerZoneModel(thresholdWatts: 200, scheme: .cycling))

        #expect(model.zones.count == 7)
        #expect(model.zone(forWatts: 100)?.number == 1)
        #expect(model.zone(forWatts: 112)?.number == 2)
        #expect(model.zone(forWatts: 170)?.number == 3)
        #expect(model.zone(forWatts: 190)?.number == 4)
        #expect(model.zone(forWatts: 230)?.number == 5)
        #expect(model.zone(forWatts: 250)?.number == 6)
        #expect(model.zone(forWatts: 310)?.number == 7)
    }

    @Test("a boundary power belongs to the zone it starts and zero is zone 1")
    func boundaries() throws {
        let model = try #require(PowerZoneModel(thresholdWatts: 250, scheme: .running))

        #expect(model.zone(forWatts: 0)?.number == 1)
        #expect(model.zone(forWatts: 199.9)?.number == 1)
        #expect(model.zone(forWatts: 200)?.number == 2)
        #expect(model.zone(forWatts: 1_000)?.number == 5)
    }

    @Test("invalid powers and thresholds give no zone")
    func invalidInputs() {
        #expect(PowerZoneModel(thresholdWatts: 0, scheme: .running) == nil)
        #expect(PowerZoneModel(thresholdWatts: -5, scheme: .cycling) == nil)
        #expect(PowerZoneModel(thresholdWatts: .nan, scheme: .running) == nil)
        let model = PowerZoneModel(thresholdWatts: 250, scheme: .running)
        #expect(model?.zone(forWatts: -1) == nil)
        #expect(model?.zone(forWatts: .infinity) == nil)
    }

    @Test("only running and cycling have a scheme")
    func schemes() {
        #expect(PowerZoneScheme.scheme(for: .running) == .running)
        #expect(PowerZoneScheme.scheme(for: .cycling) == .cycling)
        #expect(PowerZoneScheme.scheme(for: .swimming) == nil)
        #expect(PowerZoneScheme.scheme(for: .walking) == nil)
    }

    @Test("time in zone counts each sample for its window and skips invalid ones")
    func timeInZones() throws {
        let model = try #require(PowerZoneModel(thresholdWatts: 250, scheme: .running))
        let start = day(12, 1)
        let samples = [150, 150, 210, 240, 260, 300, -10].enumerated().map {
            PowerSample(time: start.addingTimeInterval(Double($0.offset) * 5), watts: Double($0.element))
        }

        let seconds = model.secondsInZones(of: samples)

        #expect(seconds == [10, 5, 5, 5, 5])
    }

    @Test("the threshold in effect is the latest of that sport and source on or before the date")
    func thresholdAsOf() {
        var profile = AthleteProfile.fixture()
        profile = profile.recordingPowerThreshold(
            PowerThresholdSettings(effectiveDate: day(1, 1), sport: .running, powerSource: .appleWatch, thresholdWatts: 240))
        profile = profile.recordingPowerThreshold(
            PowerThresholdSettings(effectiveDate: day(6, 1), sport: .running, powerSource: .appleWatch, thresholdWatts: 255))
        profile = profile.recordingPowerThreshold(
            PowerThresholdSettings(effectiveDate: day(3, 1), sport: .running, powerSource: .stryd, thresholdWatts: 300))
        profile = profile.recordingPowerThreshold(
            PowerThresholdSettings(effectiveDate: day(3, 1), sport: .cycling, powerSource: .appleWatch, thresholdWatts: 180))

        #expect(profile.powerThreshold(for: .running, source: .appleWatch, asOf: day(4, 1))?.thresholdWatts == 240)
        #expect(profile.powerThreshold(for: .running, source: .appleWatch, asOf: day(7, 1))?.thresholdWatts == 255)
        // Before the first entry, the earliest stands in, as with heart rate.
        #expect(profile.powerThreshold(for: .running, source: .appleWatch, asOf: day(1, 1).addingTimeInterval(-86_400 * 30))?.thresholdWatts == 240)
        #expect(profile.powerThreshold(for: .running, source: .stryd, asOf: day(7, 1))?.thresholdWatts == 300)
        #expect(profile.powerThreshold(for: .cycling, source: .appleWatch, asOf: day(7, 1))?.thresholdWatts == 180)
        #expect(profile.powerThreshold(for: .cycling, source: .powerMeter, asOf: day(7, 1)) == nil)
        #expect(profile.powerThreshold(for: .swimming, source: .appleWatch, asOf: day(7, 1)) == nil)
    }

    @Test("an old activity keeps the zones in effect on its date")
    func zonesAsOf() throws {
        var profile = AthleteProfile.fixture()
        profile = profile.recordingPowerThreshold(
            PowerThresholdSettings(effectiveDate: day(1, 1), sport: .running, powerSource: .appleWatch, thresholdWatts: 200))
        profile = profile.recordingPowerThreshold(
            PowerThresholdSettings(effectiveDate: day(6, 1), sport: .running, powerSource: .appleWatch, thresholdWatts: 250))

        #expect(profile.powerZoneModel(for: .running, asOf: day(3, 1))?.thresholdWatts == 200)
        #expect(profile.powerZoneModel(for: .running, asOf: day(8, 1))?.thresholdWatts == 250)
        #expect(profile.powerZoneModel(for: .swimming, asOf: day(8, 1)) == nil)
    }

    @Test("recording on the same day for the same sport and source replaces; an invalid value is ignored")
    func recording() {
        var profile = AthleteProfile.fixture()
        profile = profile.recordingPowerThreshold(
            PowerThresholdSettings(effectiveDate: day(6, 1), sport: .running, powerSource: .appleWatch, thresholdWatts: 200))
        profile = profile.recordingPowerThreshold(
            PowerThresholdSettings(effectiveDate: day(6, 1), sport: .running, powerSource: .appleWatch, thresholdWatts: 220))
        profile = profile.recordingPowerThreshold(
            PowerThresholdSettings(effectiveDate: day(6, 1), sport: .cycling, powerSource: .appleWatch, thresholdWatts: 180))
        let unchanged = profile.recordingPowerThreshold(
            PowerThresholdSettings(effectiveDate: day(7, 1), sport: .running, powerSource: .appleWatch, thresholdWatts: 0))

        #expect(profile.powerThresholdHistory.count == 2)
        #expect(profile.powerThreshold(for: .running, source: .appleWatch, asOf: day(6, 2))?.thresholdWatts == 220)
        #expect(unchanged == profile)
    }

    @Test("a profile stored before power thresholds existed decodes with none, and a history round-trips")
    func coding() throws {
        var profile = AthleteProfile.fixture()
        let encoded = try JSONEncoder().encode(profile)
        var object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "powerThresholdHistory")
        let old = try JSONDecoder().decode(AthleteProfile.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(old.powerThresholdHistory.isEmpty)

        profile = profile.recordingPowerThreshold(
            PowerThresholdSettings(
                effectiveDate: day(6, 1), sport: .running, powerSource: .stryd, thresholdWatts: 260,
                source: .test(measuredOn: day(6, 1))))
        let decoded = try JSONDecoder().decode(AthleteProfile.self, from: JSONEncoder().encode(profile))
        #expect(decoded.powerThresholdHistory == profile.powerThresholdHistory)
    }

    @Test("sources rank estimate below typed in below a fresh test, and a test ages to typed in")
    func sourceRanking() {
        let today = day(12, 1)
        let fresh = ThresholdPowerSource.test(measuredOn: day(11, 20))
        let stale = ThresholdPowerSource.test(measuredOn: day(6, 1))

        #expect(ThresholdPowerSource.estimate.reliabilityRank(asOf: today) == 0)
        #expect(ThresholdPowerSource.manual.reliabilityRank(asOf: today) == 1)
        #expect(fresh.reliabilityRank(asOf: today) == 2)
        #expect(stale.reliabilityRank(asOf: today) == 1)
        #expect(fresh.isReplaceable(by: .estimate, asOf: today) == false)
        #expect(ThresholdPowerSource.estimate.isReplaceable(by: .manual, asOf: today))
        #expect(stale.isReplaceable(by: .estimate, asOf: today) == false)
    }
}
