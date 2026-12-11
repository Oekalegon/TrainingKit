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

    /// A height as each of the three ways in gets it: given on creation, decoded, and assigned later.
    private func heights(of value: Double) throws -> [Double?] {
        let created = AthleteProfile(
            sex: .male, paceModel: PaceModel(thresholdPaceSecondsPerKilometer: 300), timeZone: .gmt,
            heartRateZoneHistory: [], heightCentimeters: value)
        let data = try JSONEncoder().encode(profile(height: 170))
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["heightCentimeters"] = value
        // JSON has no NaN or infinity: those can only come from code.
        let decoded = value.isFinite
            ? try JSONDecoder().decode(AthleteProfile.self, from: JSONSerialization.data(withJSONObject: object)).heightCentimeters
            : created.heightCentimeters
        var assigned = profile(height: 170)
        assigned.heightCentimeters = value
        return [created.heightCentimeters, decoded, assigned.heightCentimeters]
    }

    @Test("a height outside 50 to 275 cm, or not a number, counts as none, on creation, decoding and assignment", arguments: [
        0.0, -170, .nan, .infinity, 1, 49.9, 275.1, 1_000_000
    ])
    func impossibleHeights(value: Double) throws {
        #expect(try heights(of: value).allSatisfy { $0 == nil })
    }

    @Test("the limits themselves and heights between them are kept, on all three paths", arguments: [
        AthleteProfile.shortestHeightCentimeters, 170, 181.5, AthleteProfile.tallestHeightCentimeters
    ])
    func plausibleHeights(value: Double) throws {
        #expect(try heights(of: value).allSatisfy { $0 == value })
    }

    @Test("a height assigned as none stays none")
    func assignedNone() {
        var athlete = profile(height: 170)
        athlete.heightCentimeters = nil
        #expect(athlete.heightCentimeters == nil)
    }
}
