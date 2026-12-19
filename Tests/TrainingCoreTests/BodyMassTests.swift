import Foundation
import Testing
@testable import TrainingCore

@Suite("Body mass (IOS-188)")
struct BodyMassTests {
    private let day: TimeInterval = 86_400
    private let base = Date(timeIntervalSince1970: 1_700_000_000)

    private func athlete(_ readings: [BodyMassReading]) -> AthleteProfile {
        AthleteProfile.fixture(timeZoneIdentifier: "UTC").with(bodyMass: readings)
    }

    @Test("the mass on a day is the latest reading on or before it, and an earlier day gets the earliest")
    func asOf() {
        let profile = athlete([
            BodyMassReading(date: base, kilograms: 70),
            BodyMassReading(date: base.addingTimeInterval(30 * day), kilograms: 68),
        ])
        #expect(profile.bodyMassKilograms(asOf: base.addingTimeInterval(10 * day)) == 70)
        #expect(profile.bodyMassKilograms(asOf: base.addingTimeInterval(30 * day)) == 68)
        #expect(profile.bodyMassKilograms(asOf: base.addingTimeInterval(90 * day)) == 68)
        #expect(profile.bodyMassKilograms(asOf: base.addingTimeInterval(-10 * day)) == 70)
    }

    @Test("without readings, or with only implausible ones, there is no mass")
    func none() {
        #expect(athlete([]).bodyMassKilograms(asOf: base) == nil)
        #expect(athlete([BodyMassReading(date: base, kilograms: 7)]).bodyMassKilograms(asOf: base) == nil)
        #expect(athlete([BodyMassReading(date: base, kilograms: .nan)]).bodyMassKilograms(asOf: base) == nil)
    }

    @Test("a profile stored before body mass existed still decodes, with none")
    func oldProfile() throws {
        let data = try JSONEncoder().encode(athlete([]))
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "bodyMassHistory")
        let old = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(AthleteProfile.self, from: old).bodyMassHistory.isEmpty)
    }
}

private extension AthleteProfile {
    func with(bodyMass: [BodyMassReading]) -> AthleteProfile {
        var copy = self
        copy.bodyMassHistory = bodyMass
        return copy
    }
}
