import TrainingCore
import Foundation
import SwiftData

/// The persisted row for a completed `Activity`.
///
/// Every field beyond `id`, `sourceKey` (needed to look a record up by id or by `ActivitySource`),
/// and `start` (needed to filter by date range without decoding `payload`) is a single
/// JSON-encoded `payload` rather than one SwiftData attribute per `Activity` field — `Activity` is
/// already `Codable` and round-trips exactly, and exploding every nested type (`HeartRateSample`,
/// `SpeedSample`, `ElevationStats`, ...) into its own attributes or relationships would multiply
/// the schema for no query benefit MVP 1 actually needs.
///
/// Every stored property has a default value, and none is `@Attribute(.unique)` — both required
/// for a SwiftData model to be usable in a CloudKit-backed `ModelConfiguration`. Uniqueness-by-id
/// is instead enforced by ``SwiftDataStore``, which always looks a record up by `id` before
/// deciding whether to update it or insert a new one.
///
/// The class is public — and `id` with it — so a host app can include it in a `Schema`/
/// `ModelContainer` of its own composition (alongside its own models, or with a different
/// `ModelConfiguration`) rather than being restricted to ``TrainingPersistenceContainer``'s, and
/// run its own lightweight id-based queries against it. `sourceKey` and `payload` stay internal:
/// they're a storage detail of the JSON-blob encoding this file's doc explains above, not a shape
/// external code should read or write directly — ``init(activity:)``/``toActivity()``/
/// ``update(from:)`` are the sanctioned way in and out.
@Model
public final class ActivityRecord {
    /// Mirrors `Activity.id`.
    public var id: UUID = UUID()
    /// A stable string key derived from `Activity.source`, so
    /// `ActivityStore.activity(source:)`/`deleteActivity(source:)` can look a record up without
    /// decoding `payload`.
    var sourceKey: String = ""
    /// Mirrors `Activity.start`, so `ActivityStore.activities(in:)` can filter by date range in
    /// the `FetchDescriptor`'s predicate instead of fetching and decoding every row.
    var start: Date = Date(timeIntervalSince1970: 0)
    /// The JSON-encoded `Activity`.
    var payload: Data = Data()

    init(id: UUID, sourceKey: String, start: Date, payload: Data) {
        self.id = id
        self.sourceKey = sourceKey
        self.start = start
        self.payload = payload
    }
}

extension ActivityRecord {
    /// Creates an activity record by encoding `activity`.
    ///
    /// - Parameter activity: The activity to persist.
    public convenience init(activity: Activity) throws {
        self.init(
            id: activity.id,
            sourceKey: activity.source.persistenceKey,
            start: activity.start,
            payload: try PersistenceCoding.encode(activity)
        )
    }

    /// Decodes `payload` back into an `Activity`.
    public func toActivity() throws -> Activity {
        try PersistenceCoding.decode(Activity.self, from: payload)
    }

    /// Decodes just the summary fields of `payload`, skipping the samples.
    func toListItem() throws -> ActivityListItem {
        let fields = try PersistenceCoding.decode(SummaryFields.self, from: payload)
        return ActivityListItem(
            id: id, sport: fields.sport.sport, venue: fields.venue ?? fields.sport.legacyVenue, start: fields.start, duration: fields.duration,
            distanceMeters: fields.distanceMeters, linkedPlanID: fields.linkedPlanID,
            isCalendarImport: fields.isCalendarImport ?? false, title: fields.title, tags: fields.tags,
            shoeID: fields.shoeID
        )
    }

    /// The activity of `payload` with only its identity, sport, power source and power efforts, read without building
    /// the samples; `nil` when it has no power efforts.
    func toPowerEffortActivity() throws -> Activity? {
        let fields = try PersistenceCoding.decode(PowerEffortFields.self, from: payload)
        guard let efforts = fields.powerEfforts else { return nil }
        var activity = Activity(
            id: id, source: fields.source, sport: fields.sport.sport, venue: fields.venue ?? fields.sport.legacyVenue,
            start: fields.start, duration: fields.duration)
        activity.powerSource = fields.powerSource
        activity.powerEfforts = efforts
        return activity
    }

    /// The activity of `payload` with only its identity, sport and best efforts, read without building the samples;
    /// `nil` when it has no best efforts.
    func toBestEffortActivity() throws -> Activity? {
        let fields = try PersistenceCoding.decode(BestEffortReadFields.self, from: payload)
        guard let efforts = fields.bestEfforts else { return nil }
        var activity = Activity(
            id: id, source: fields.source, sport: fields.sport.sport, venue: fields.venue ?? fields.sport.legacyVenue,
            start: fields.start, duration: fields.duration)
        activity.bestEfforts = efforts
        return activity
    }

    /// Whether `payload` is a run written without best efforts, read without building the samples.
    func lacksBestEfforts() throws -> Bool {
        let fields = try PersistenceCoding.decode(BestEffortFields.self, from: payload)
        return (fields.sport.sport == .running && fields.bestEfforts == nil)
            || (fields.powerEfforts == nil && fields.powerSamples?.isEmpty == false)
    }

    /// Whether `payload` was written without weather, read without building the samples.
    func lacksWeather() throws -> Bool {
        try PersistenceCoding.decode(WeatherFields.self, from: payload).weather == nil
    }

    /// Which series `payload` was written without, read without building the samples.
    func missingSeries() throws -> (elevation: Bool, cadence: Bool, runningDynamics: Bool, power: Bool) {
        let fields = try PersistenceCoding.decode(SeriesFields.self, from: payload)
        let lacksPower = fields.powerSamples == nil || (fields.powerSamples?.isEmpty == false && fields.powerSource == nil)
        return (fields.elevationSamples == nil, fields.cadenceSamples == nil, fields.runningDynamics == nil, lacksPower)
    }

    /// Decodes anything, so a series' presence can be seen without decoding its samples.
    private struct Present: Decodable {
        init(from decoder: Decoder) throws {}
    }

    private struct SeriesFields: Decodable {
        let elevationSamples: Present?
        let cadenceSamples: Present?
        let runningDynamics: Present?
        let powerSamples: [Skipped]?
        let powerSource: Present?
    }

    private struct WeatherFields: Decodable {
        let weather: Weather?
    }

    /// Whether `payload` has heart rate but was written without its sensors, read without building the samples.
    func lacksHeartRateSensor() throws -> Bool {
        let fields = try PersistenceCoding.decode(HeartRateSensorFields.self, from: payload)
        return fields.heartRateSensors == nil && fields.heartRate?.isEmpty == false
    }

    private struct HeartRateSensorFields: Decodable {
        let heartRateSensors: [HeartRateSensor]?
        let heartRate: [Skipped]?
    }

    /// An element that is only counted.
    private struct Skipped: Decodable {}

    private struct BestEffortFields: Decodable {
        let sport: StoredSport
        let bestEfforts: [BestEffort]?
        let powerSamples: [Skipped]?
        let powerEfforts: Present?
    }

    /// The fields of an encoded `Activity` that ``toBestEffortActivity()`` reads; the decoder ignores the rest.
    private struct BestEffortReadFields: Decodable {
        let source: ActivitySource
        let sport: StoredSport
        let venue: Venue?
        let start: Date
        let duration: TimeInterval
        let bestEfforts: [BestEffort]?
    }

    /// The fields of an encoded `Activity` that ``toPowerEffortActivity()`` reads; the decoder ignores the rest.
    private struct PowerEffortFields: Decodable {
        let source: ActivitySource
        let sport: StoredSport
        let venue: Venue?
        let start: Date
        let duration: TimeInterval
        let powerSource: PowerSource?
        let powerEfforts: PowerEfforts?
    }

    /// The fields of an encoded `Activity` that ``toListItem()`` reads; the decoder ignores the rest.
    private struct SummaryFields: Decodable {
        let sport: StoredSport
        let venue: Venue?
        let start: Date
        let duration: TimeInterval
        let distanceMeters: Double?
        let linkedPlanID: UUID?
        let isCalendarImport: Bool?
        let title: String?
        let tags: [ActivityTag]?
        let shoeID: UUID?
    }

    /// Replaces this record's `sourceKey`/`start`/`payload` with `activity`'s, leaving `id`
    /// unchanged.
    ///
    /// - Parameter activity: The activity to update this record from.
    public func update(from activity: Activity) throws {
        sourceKey = activity.source.persistenceKey
        start = activity.start
        payload = try PersistenceCoding.encode(activity)
    }
}
