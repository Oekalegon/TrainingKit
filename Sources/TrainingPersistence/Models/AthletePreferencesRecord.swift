import Foundation
import SwiftData
import TrainingCore

/// The athlete's own preferences, the only part of the profile that syncs through CloudKit
/// (MVP2-131): name, picture, time zone, week start, main sport and venue, the pace history and the
/// HealthKit resting-heart-rate switch and the run availability (MVP5-104). All of it is typed or chosen by the athlete.
///
/// The rest of the profile (sex, date of birth, the heart-rate settings, which come from HealthKit, and the
/// height, IOS-154) stays in the local-only ``AthleteProfileRecord``, since Apple's guideline 5.1.3(ii) forbids storing
/// health information in iCloud. The height is typed by the athlete, but it is body data all the same, so each device
/// keeps its own. One row per store, like ``AthleteProfileRecord``;
/// ``SwiftDataStore`` merges the two when it reads the profile.
///
/// The synced preferences win on read and sync is last-writer-wins, so a device running an older
/// version that doesn't know a field (for instance ``AthletePreferences/runAvailability``) writes
/// the record without it and clears it for the others until they save it again.
@Model
public final class AthletePreferencesRecord {
    /// The JSON-encoded ``AthletePreferences``.
    var payload: Data = Data()

    init(payload: Data) {
        self.payload = payload
    }
}

/// What ``AthletePreferencesRecord`` stores: the fields of `AthleteProfile` that sync.
struct AthletePreferences: Codable, Equatable {
    var name: String
    var avatarImageData: Data?
    var timeZone: TimeZone
    var weekStartsOn: Weekday
    var mainSport: Sport
    var mainVenue: Venue?
    var paceHistory: [PaceSettings]
    var usesHealthKitRestingHeartRate: Bool
    var runAvailability: RunAvailability

    /// The preferences part of `profile`.
    init(of profile: AthleteProfile) {
        name = profile.name
        avatarImageData = profile.avatarImageData
        timeZone = profile.timeZone
        weekStartsOn = profile.weekStartsOn
        mainSport = profile.mainSport
        mainVenue = profile.mainVenue
        paceHistory = profile.paceHistory
        usesHealthKitRestingHeartRate = profile.usesHealthKitRestingHeartRate
        runAvailability = profile.runAvailability
    }

    private enum CodingKeys: String, CodingKey {
        case name, avatarImageData, timeZone, weekStartsOn, mainSport, mainVenue, paceHistory
        case usesHealthKitRestingHeartRate, runAvailability
    }

    /// Decodes the preferences; a payload written before ``runAvailability`` existed gets no
    /// availability instead of failing the whole profile.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        avatarImageData = try container.decodeIfPresent(Data.self, forKey: .avatarImageData)
        timeZone = try container.decode(TimeZone.self, forKey: .timeZone)
        weekStartsOn = try container.decode(Weekday.self, forKey: .weekStartsOn)
        mainSport = try container.decode(Sport.self, forKey: .mainSport)
        mainVenue = try container.decodeIfPresent(Venue.self, forKey: .mainVenue)
        paceHistory = try container.decode([PaceSettings].self, forKey: .paceHistory)
        usesHealthKitRestingHeartRate = try container.decode(Bool.self, forKey: .usesHealthKitRestingHeartRate)
        runAvailability = try container.decodeIfPresent(RunAvailability.self, forKey: .runAvailability) ?? RunAvailability()
    }

    /// `profile` with these preferences in place of its own.
    func apply(to profile: AthleteProfile) -> AthleteProfile {
        var merged = profile
        merged.name = name
        merged.avatarImageData = avatarImageData
        merged.timeZone = timeZone
        merged.weekStartsOn = weekStartsOn
        merged.mainSport = mainSport
        merged.mainVenue = mainVenue
        merged.paceHistory = paceHistory
        merged.usesHealthKitRestingHeartRate = usesHealthKitRestingHeartRate
        merged.runAvailability = runAvailability
        return merged
    }
}

extension AthletePreferencesRecord {
    /// Creates the record for `preferences`.
    convenience init(preferences: AthletePreferences) throws {
        self.init(payload: try PersistenceCoding.encode(preferences))
    }

    /// Decodes `payload` back into the preferences.
    func toPreferences() throws -> AthletePreferences {
        try PersistenceCoding.decode(AthletePreferences.self, from: payload)
    }

    /// Replaces `payload` with `preferences`.
    func update(from preferences: AthletePreferences) throws {
        payload = try PersistenceCoding.encode(preferences)
    }
}
