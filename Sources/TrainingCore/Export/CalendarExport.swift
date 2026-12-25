import Foundation

/// A day-by-day export of an athlete's training calendar over a chosen period (MVP2-100), for
/// analysis outside the app, e.g. a season plan in a spreadsheet or another tool.
///
/// Each ``Day`` lists every completed activity and every still-to-do planned workout on it, plus
/// that day's fitness metrics. Missed plans (before today, never performed) are left out: they
/// never became training load. A plan that was performed appears once, inside its completed
/// activity's ``Entry/plan``, rather than as a second entry.
///
/// Built by ``TrainingModel/calendarExport(from:through:templates:asOf:)``. Encode it with
/// ``jsonData()`` so dates, day strings and number handling match the documented format.
public struct CalendarExport: Sendable, Codable, Hashable {
    /// The format version, bumped when a field is renamed or removed (adding fields doesn't).
    public static let currentSchemaVersion = 1

    /// The format version this export was written with.
    public let schemaVersion: Int
    /// When the export was made.
    public let generatedAt: Date
    /// The athlete's time zone identifier, e.g. `Europe/Amsterdam`. Every ``Day/date`` is a
    /// calendar day in this zone.
    public let timeZone: String
    /// The first day of the period, as `yyyy-MM-dd`.
    public let firstDay: String
    /// The last day of the period, as `yyyy-MM-dd`, inclusive.
    public let lastDay: String
    /// One entry per calendar day from ``firstDay`` through ``lastDay``, in order, including days
    /// with no activities.
    public let days: [Day]
    /// The custom templates the planned entries were built from (MVP2-141), each once, so an import
    /// can add them to the library. A built-in template isn't repeated here: every app has it, and
    /// an entry's ``Entry/templateID`` is enough. Empty in a file written before this was added.
    public let templates: [Template]

    /// One calendar day.
    public struct Day: Sendable, Codable, Hashable {
        /// The day, as `yyyy-MM-dd` in ``CalendarExport/timeZone``.
        public let date: String
        /// The day's fitness metrics, or `nil` when the series doesn't reach this day (no
        /// activities or plans on or before it).
        public let metrics: Metrics?
        /// The day's completed activities, then its planned workouts, each in time order.
        public let activities: [Entry]
    }

    /// A day's fitness metrics (see ``FitnessMetrics``).
    public struct Metrics: Sendable, Codable, Hashable {
        /// The day's total load, in TRIMP. Actual load up to today, expected load after.
        public let load: Double
        /// Chronic training load ("fitness").
        public let ctl: Double
        /// Acute training load ("fatigue").
        public let atl: Double
        /// Training stress balance ("form"): yesterday's CTL minus yesterday's ATL.
        public let tsb: Double
        /// Training monotony over the trailing window, or `nil` when it's undefined (a perfectly
        /// flat window, such as a week of rest).
        public let monotony: Double?
        /// Training strain over the trailing window, or `nil` when monotony is undefined.
        public let strain: Double?
        /// `true` when the day's load includes an estimate (a planned workout).
        public let isProjected: Bool
        /// `true` while CTL and ATL are still ramping up from too little history.
        public let isWarmingUp: Bool
    }

    /// A completed activity or a planned workout.
    public struct Entry: Sendable, Codable, Hashable {
        /// Whether the entry was performed or is still to do.
        public enum Status: String, Sendable, Codable, Hashable {
            /// A recorded activity.
            case completed
            /// A planned workout for today or later that hasn't been performed yet.
            case planned
        }

        /// Where ``Entry/trimp`` came from.
        public enum TRIMPSource: String, Sendable, Codable, Hashable {
            /// Computed from the activity's heart rate.
            case heartRate
            /// Estimated from duration and perceived exertion (no heart rate).
            case perceivedExertion
            /// Estimated from the planned workout's steps.
            case estimated
            /// The plan's own expected-load override.
            case override
            /// Entered by hand for a completed activity.
            case manual
        }

        /// Whether this was performed or is still planned.
        public let status: Status
        /// When a completed activity started. `nil` for a planned workout, which has a day but no
        /// time.
        public let start: Date?
        /// The workout's name: the planned workout's, or for a completed activity the name of the
        /// plan it fulfilled. `nil` for a completed activity with no linked plan, since recorded
        /// activities have no name of their own.
        public let name: String?
        /// The sport, e.g. `running`, `cycling`, `coreStrengthTraining`; an unrecognised sport is
        /// its own label.
        public let sport: String
        /// Where the activity happened or is planned, if known (``Venue``'s `indoor`/`outdoor`, with
        /// an optional surface). Absent in files written before venues existed, which spelled indoor and
        /// outdoor running as the sports `indoorRunning` and `outdoorRunning`.
        public let venue: Venue?
        /// The workout template the planned workout was built from, e.g. `Tempo Run`, if known.
        public let template: String?
        /// The id of that template (MVP2-141). A custom template's definition is in
        /// ``CalendarExport/templates``; a built-in one is known to every app. `nil` for a workout
        /// not built from a template, and for a completed activity.
        public let templateID: String?
        /// The parameter values the planned workout was instantiated with, by parameter key, when it
        /// has a ``templateID`` (MVP2-141).
        public let parameterValues: [String: Double]?
        /// For a completed activity read from HealthKit, the id of its workout there (MVP2-107): what
        /// lets an import on another device store the activity under the same source, so that
        /// HealthKit's own import of the workout later replaces it in place. `nil` for a planned
        /// entry, and for an activity from any other source.
        public let sourceID: String?
        /// The intensity category: `veryLow`, `low`, `medium` or `high`. What was performed for a
        /// completed activity, what's intended for a planned one.
        public let intensity: String?
        /// Training load in TRIMP: actual for a completed activity, expected for a planned one.
        /// `nil` when it couldn't be computed, including a heart-rate recording that yielded no
        /// load at all (too few samples, or no heart-rate zones in effect on that date).
        public let trimp: Double?
        /// Where ``trimp`` came from.
        public let trimpSource: TRIMPSource?
        /// Duration in seconds. For a completed activity this is elapsed time, including pauses
        /// (and, for a joined activity, the gap between its pieces), not moving time. For a planned
        /// workout it's the expected duration; a distance-based step's time is projected from the
        /// athlete's pace model.
        public let durationSeconds: Double
        /// Distance in meters: recorded, or expected for a planned workout. For a time-based planned
        /// workout this is projected from the athlete's pace model, the converted figure the week
        /// view itself doesn't show yet (MVP2-35). `nil` when unknown, e.g. a strength session, or a
        /// time-based plan for an athlete without zone settings.
        public let distanceMeters: Double?
        /// For a completed activity that fulfilled a plan, what that plan expected.
        public let plan: PlannedValues?
        /// The workout's steps (intervals, warm-up, ...) with block repetitions expanded, in order:
        /// the planned workout's, or for a completed activity the steps of the plan it fulfilled,
        /// which are what was intended, not what was recorded. Empty for a completed activity with
        /// no linked plan, since recorded activities carry no laps or steps.
        public let steps: [Step]
        /// The planned workout's notes (KIT-37), of a planned entry or of the plan a completed activity fulfilled.
        /// `null` without notes, and absent from files written before notes existed.
        public internal(set) var notes: String? = nil
    }

    /// One step of a planned workout.
    public struct Step: Sendable, Codable, Hashable {
        /// The step's role, with the same names as ``StepKind``: `warmup`, `work`, `recovery` or `cooldown`.
        public let kind: String
        /// Index of the step's block in the workout, from 0.
        public let block: Int
        /// Which repetition of the block this step belongs to, from 1.
        public let repetition: Int
        /// What ends the step: `time`, `distance` or `open`.
        public let goal: String
        /// The step's duration in seconds: the goal for a `time` step, otherwise projected from
        /// the athlete's pace model (or the default for an `open` step). `0` if the projection
        /// isn't a finite number.
        public let durationSeconds: Double
        /// The step's distance in meters: the goal for a `distance` step, otherwise projected from
        /// the pace model. `nil` when it can't be projected (no zone settings).
        public let distanceMeters: Double?
        /// The intensity the step targets, if any.
        public let target: Target?
        /// The second target shown alongside ``target`` (``WorkoutStep/companionTarget``), if any;
        /// absent from files written before it existed.
        public let companionTarget: Target?
    }

    /// The intensity a ``Step`` targets.
    public struct Target: Sendable, Codable, Hashable {
        /// `heartRateZone`, `heartRateZoneRange`, `phaseIntensity` (no zone and no range), `heartRateRange`, `pace`, `power` or `rpe`.
        public let type: String
        /// The zone, for `heartRateZone`.
        public let zone: Int?
        /// The perceived exertion, for `rpe`.
        public let rpe: Int?
        /// The lower bound of a range: zone position for `heartRateZoneRange`, bpm for `heartRateRange`, watts for `power`, and for `pace` the
        /// unit the workout was authored in (``IntensityTarget`` doesn't fix one).
        public let min: Double?
        /// The upper bound of a range.
        public let max: Double?
    }

    /// What a plan expected, attached to the completed activity that fulfilled it.
    public struct PlannedValues: Sendable, Codable, Hashable {
        /// The planned workout's name.
        public let name: String
        /// The template it was built from, if known.
        public let template: String?
        /// The expected load, in TRIMP.
        public let trimp: Double
        /// Whether ``trimp`` is the plan's override or an estimate.
        public let trimpSource: Entry.TRIMPSource
        /// The expected duration, in seconds (forecast from the athlete's paces for distance and open
        /// steps; see ``CalendarExportBuilder/paceHistory``).
        public let durationSeconds: Double
        /// The expected distance, in meters (forecast from the athlete's paces for time and open steps),
        /// if it can be projected.
        public let distanceMeters: Double?
    }

    /// Reads an export written by ``jsonData()``.
    ///
    /// - Parameter data: The file's contents.
    /// - Returns: The export.
    /// - Throws: ``CalendarImportError/unreadable`` if `data` isn't an export, or
    ///   ``CalendarImportError/unsupportedSchemaVersion(found:supported:)`` if it was written with a
    ///   newer format than ``currentSchemaVersion``.
    public static func decode(from data: Data) throws(CalendarImportError) -> CalendarExport {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let export: CalendarExport
        do {
            export = try decoder.decode(CalendarExport.self, from: data)
        } catch {
            throw .unreadable
        }
        guard export.schemaVersion <= currentSchemaVersion else {
            throw .unsupportedSchemaVersion(found: export.schemaVersion, supported: currentSchemaVersion)
        }
        return export
    }

    /// The export as pretty-printed JSON with sorted keys and ISO 8601 dates.
    ///
    /// `nil` values are written as `null` rather than left out, so every day and entry has the
    /// same keys.
    ///
    /// - Returns: UTF-8 JSON.
    /// - Throws: `EncodingError` if encoding fails (it shouldn't: non-finite numbers are already
    ///   `nil`).
    public func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }
}

extension CalendarExport {
    /// Decodes an export, reading a missing `templates` as empty so files written before templates
    /// were added (MVP2-141) still load.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        generatedAt = try container.decode(Date.self, forKey: .generatedAt)
        timeZone = try container.decode(String.self, forKey: .timeZone)
        firstDay = try container.decode(String.self, forKey: .firstDay)
        lastDay = try container.decode(String.self, forKey: .lastDay)
        days = try container.decode([Day].self, forKey: .days)
        templates = try container.decodeIfPresent([Template].self, forKey: .templates) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, generatedAt, timeZone, firstDay, lastDay, days, templates
    }
}

// Explicit encoders: the synthesized ones skip `nil` values, but the format promises `null`, so
// every day and entry carries the same keys for tools that expect a fixed shape.

extension CalendarExport.Day {
    private enum CodingKeys: String, CodingKey { case date, metrics, activities }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(date, forKey: .date)
        try container.encode(metrics, forKey: .metrics)
        try container.encode(activities, forKey: .activities)
    }
}

extension CalendarExport.Metrics {
    private enum CodingKeys: String, CodingKey {
        case load, ctl, atl, tsb, monotony, strain, isProjected, isWarmingUp
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(load, forKey: .load)
        try container.encode(ctl, forKey: .ctl)
        try container.encode(atl, forKey: .atl)
        try container.encode(tsb, forKey: .tsb)
        try container.encode(monotony, forKey: .monotony)
        try container.encode(strain, forKey: .strain)
        try container.encode(isProjected, forKey: .isProjected)
        try container.encode(isWarmingUp, forKey: .isWarmingUp)
    }
}

extension CalendarExport.Entry {
    private enum CodingKeys: String, CodingKey {
        case status, start, name, sport, venue, template, templateID, parameterValues, sourceID, intensity, trimp, trimpSource
        case durationSeconds, distanceMeters, plan, steps, notes
    }

    /// Decodes an entry, reading a missing `steps` as empty so files written before steps were
    /// added (MVP2-102) still load.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        status = try container.decode(CalendarExport.Entry.Status.self, forKey: .status)
        start = try container.decodeIfPresent(Date.self, forKey: .start)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        sport = try container.decode(String.self, forKey: .sport)
        venue = try container.decodeIfPresent(Venue.self, forKey: .venue)
        template = try container.decodeIfPresent(String.self, forKey: .template)
        templateID = try container.decodeIfPresent(String.self, forKey: .templateID)
        parameterValues = try container.decodeIfPresent([String: Double].self, forKey: .parameterValues)
        sourceID = try container.decodeIfPresent(String.self, forKey: .sourceID)
        intensity = try container.decodeIfPresent(String.self, forKey: .intensity)
        trimp = try container.decodeIfPresent(Double.self, forKey: .trimp)
        trimpSource = try container.decodeIfPresent(CalendarExport.Entry.TRIMPSource.self, forKey: .trimpSource)
        durationSeconds = try container.decode(Double.self, forKey: .durationSeconds)
        distanceMeters = try container.decodeIfPresent(Double.self, forKey: .distanceMeters)
        plan = try container.decodeIfPresent(CalendarExport.PlannedValues.self, forKey: .plan)
        steps = try container.decodeIfPresent([CalendarExport.Step].self, forKey: .steps) ?? []
        notes = try container.decodeIfPresent(String.self, forKey: .notes)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(status, forKey: .status)
        try container.encode(start, forKey: .start)
        try container.encode(name, forKey: .name)
        try container.encode(sport, forKey: .sport)
        try container.encode(venue, forKey: .venue)
        try container.encode(template, forKey: .template)
        try container.encode(templateID, forKey: .templateID)
        try container.encode(parameterValues, forKey: .parameterValues)
        try container.encode(sourceID, forKey: .sourceID)
        try container.encode(intensity, forKey: .intensity)
        try container.encode(trimp, forKey: .trimp)
        try container.encode(trimpSource, forKey: .trimpSource)
        try container.encode(durationSeconds, forKey: .durationSeconds)
        try container.encode(distanceMeters, forKey: .distanceMeters)
        try container.encode(plan, forKey: .plan)
        try container.encode(steps, forKey: .steps)
        try container.encode(notes, forKey: .notes)
    }
}

extension CalendarExport.PlannedValues {
    private enum CodingKeys: String, CodingKey {
        case name, template, trimp, trimpSource, durationSeconds, distanceMeters
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(template, forKey: .template)
        try container.encode(trimp, forKey: .trimp)
        try container.encode(trimpSource, forKey: .trimpSource)
        try container.encode(durationSeconds, forKey: .durationSeconds)
        try container.encode(distanceMeters, forKey: .distanceMeters)
    }
}

extension CalendarExport.Step {
    private enum CodingKeys: String, CodingKey { case kind, block, repetition, goal, durationSeconds, distanceMeters, target, companionTarget }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encode(block, forKey: .block)
        try container.encode(repetition, forKey: .repetition)
        try container.encode(goal, forKey: .goal)
        try container.encode(durationSeconds, forKey: .durationSeconds)
        try container.encode(distanceMeters, forKey: .distanceMeters)
        try container.encode(target, forKey: .target)
        try container.encode(companionTarget, forKey: .companionTarget)
    }
}

extension CalendarExport.Target {
    private enum CodingKeys: String, CodingKey { case type, zone, rpe, min, max }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        try container.encode(zone, forKey: .zone)
        try container.encode(rpe, forKey: .rpe)
        try container.encode(min, forKey: .min)
        try container.encode(max, forKey: .max)
    }
}
