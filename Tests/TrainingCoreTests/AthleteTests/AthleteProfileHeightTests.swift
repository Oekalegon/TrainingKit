import Foundation
import Testing
@testable import TrainingCore

@Suite("AthleteProfile height (IOS-154)")
struct AthleteProfileHeightTests {
    private func profile(height: Double?) -> AthleteProfile {
        var profile = AthleteProfile.fixture(timeZoneIdentifier: "UTC")
        profile.heightCentimeters = height
        return profile
    }

    @Test("a profile has no height until one is given")
    func noneByDefault() {
        #expect(AthleteProfile.fixture(timeZoneIdentifier: "UTC").heightCentimeters == nil)
    }

    @Test("the height round-trips through JSON")
    func roundTrips() throws {
        let original = profile(height: 181.5)
        let decoded = try JSONDecoder().decode(AthleteProfile.self, from: JSONEncoder().encode(original))
        #expect(decoded.heightCentimeters == 181.5)
        #expect(decoded == original)
    }

    @Test("a profile stored before the height existed still decodes, with none")
    func decodesLegacyPayload() throws {
        let data = try JSONEncoder().encode(profile(height: 181.5))
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "heightCentimeters")
        let legacy = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(AthleteProfile.self, from: legacy).heightCentimeters == nil)
    }

    @Test("a height of zero, below zero, not a number or over the tallest counts as none, on creation and on decoding")
    func impossibleHeights() throws {
        for value in [0.0, -170, .nan, .infinity, 1_000_000] {
            let made = AthleteProfile(
                sex: .male, paceModel: PaceModel(thresholdPaceSecondsPerKilometer: 300), timeZone: .gmt,
                heartRateZoneHistory: [], heightCentimeters: value)
            #expect(made.heightCentimeters == nil)
        }
        let data = try JSONEncoder().encode(profile(height: 170))
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["heightCentimeters"] = -5.0
        let decoded = try JSONDecoder().decode(AthleteProfile.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.heightCentimeters == nil)
    }

    @Test("a height assigned later is checked like one given on creation")
    func assignedHeights() {
        var athlete = profile(height: 170)
        for value in [0.0, -170, .nan, .infinity, AthleteProfile.tallestHeightCentimeters + 1] {
            athlete.heightCentimeters = 170
            athlete.heightCentimeters = value
            #expect(athlete.heightCentimeters == nil)
        }
        athlete.heightCentimeters = AthleteProfile.tallestHeightCentimeters
        #expect(athlete.heightCentimeters == AthleteProfile.tallestHeightCentimeters)
        athlete.heightCentimeters = nil
        #expect(athlete.heightCentimeters == nil)
    }
}
