import Foundation

/// A completed activity, imported or entered manually.
///
/// Heart-rate and speed samples are kept on the activity, not just the resulting
/// ``TrainingLoad``, so a recalculation with a changed `maxHeartRateBPM` or a different
/// ``LoadCalculator`` is possible without re-importing. Elevation, cadence and running dynamics are kept as series for
/// charts (``elevationSamples``, ``cadenceSamples``, ``runningDynamics``, ``powerSamples``) next to their summaries, and the geographic area
/// covered as a box (``GeographicBounds``); the GPS track itself is in a ``RouteStore``.
public struct Activity: Identifiable, Sendable, Codable, Hashable {
    /// A stable identifier for this activity, independent of ``source``.
    public let id: UUID
    /// Where this activity came from, and the key used to dedupe re-imports.
    public var source: ActivitySource
    /// The kind of activity performed.
    public var sport: Sport
    /// Where the activity took place, if known.
    public var venue: Venue?
    /// When the activity began.
    public var start: Date
    /// How long the activity lasted.
    public var duration: TimeInterval
    /// Total distance covered, if the source/sport reports one.
    public var distanceMeters: Double?
    /// May be empty for sports/sources without heart-rate data; see ``DurationRPECalculator``.
    public var heartRate: [HeartRateSample]
    /// May be empty for sports/sources without speed data (e.g. indoor strength training).
    public var speed: [SpeedSample]
    /// Summarized elevation, if the source reports one; see ``ElevationStats``.
    public var elevation: ElevationStats?
    /// Summarized cadence, if the source reports one; see ``CadenceStats``.
    public var cadence: CadenceStats?
    /// Altitude over time, from the route. `nil` means never worked out (no route read yet, or
    /// imported before series were); empty means the activity has no altitude.
    public var elevationSamples: [ElevationSample]?
    /// Cadence over time. `nil` means never read; empty means the source had none.
    public var cadenceSamples: [CadenceSample]?
    /// Vertical oscillation, ground contact time and stride length over time (IOS-129). `nil` means never
    /// read; an empty series set means the source had none.
    public var runningDynamics: RunningDynamicsSeries?
    /// Running or cycling power over time (IOS-128). `nil` means never read; empty means the source had none.
    public var powerSamples: [PowerSample]?
    /// The kind of device the power came from (IOS-184); `nil` until it is read, which counts as
    /// ``PowerSource/unrecordedDefault``. Only set once there is power to speak of.
    public var powerSource: PowerSource?
    /// The ascent and descent the recording device wrote into the workout, if any.
    public var recordedElevation: RecordedElevation?
    /// The geographic area this activity took place within, if the source reports GPS data.
    public var geographicBounds: GeographicBounds?
    /// Borg CR10 rating of perceived exertion (1...10), used by ``DurationRPECalculator`` when
    /// no heart-rate data is available.
    public var perceivedExertion: Int?
    /// The name the athlete gave this activity (IOS-119), or `nil` to name it after its plan or sport.
    public var title: String?
    /// The athlete's own notes about this activity (IOS-119).
    public var notes: String?
    /// The tags the athlete chose (IOS-120), or `nil` while they haven't, and the linked plan's tag applies
    /// (see ``TrainingModel/tags(for:)``). An empty array means the athlete removed them all.
    public var tags: [ActivityTag]?
    /// The ``Shoe`` it was done in (IOS-145), or `nil` for none or unknown.
    public var shoeID: UUID?
    /// How the athlete wants this activity's maps to look (IOS-149), as the app names it (such as `dark`), or `nil` for the
    /// app's default. Stored with the activity so that every device draws it the same way; the kit doesn't read it.
    /// `nil` also means "never chosen": a join that is rebuilt takes its pieces' look then, so an app that lets the athlete
    /// choose its default stores a name for that too (the app's `automatic`).
    public var mapType: String?
    /// Set by ``PlanReconciler`` once this activity is matched to a ``PlannedActivity``.
    public var linkedPlanID: UUID?
    /// The ``PlannedActivity`` this workout was started from on the Apple Watch, if the source
    /// reports one (the id of the scheduled `WorkoutPlan`, which is the plan's own id).
    ///
    /// A hint, not a link: ``PlanReconciler`` turns it into ``linkedPlanID`` when that plan still
    /// exists, is unmatched and falls on the activity's day, and otherwise ignores it.
    public var scheduledPlanID: UUID?
    /// The steps of the plan this workout was started from, as the Watch recorded them (MVP2-146), in
    /// order; empty for a workout that wasn't started from a plan, for one imported before steps were
    /// read, and for a joined activity (its pieces' steps belong to different workouts). See
    /// ``ActivityStepAligner`` for laying them over the plan.
    public var steps: [ActivityStep]
    /// A training load carried in from outside (MVP2-107), in TRIMP: the figure a calendar export file
    /// gave for an activity whose heart rate the file doesn't hold. ``ImportedLoadCalculator`` uses it
    /// when there are no heart-rate samples to score. `nil` for every other activity.
    public var importedLoad: Double?
    /// Whether this activity was made from a calendar export file (MVP2-107), not read from its source:
    /// a placeholder with a start, a duration, a distance and a load but no heart rate, which the real
    /// workout replaces when HealthKit imports it. `false` for every other activity.
    public var isCalendarImport: Bool
    /// Whether the athlete chose ``sport`` and ``venue`` themselves (``TrainingModel/setSport(_:venue:forActivityID:asOf:)``),
    /// so a re-import or a rebuilt join keeps them instead of the source's. Defaults to `false`.
    public var isSportEdited: Bool
    /// The watch's battery charge (0...1) when the workout started and when it ended, as the TrainingApp
    /// watch app writes it into the workout (WATCH-119); `nil` for a workout recorded by anything else and
    /// for a joined activity (the time between its pieces isn't a run's drain). See ``batteryDrainPerHour``.
    public var batteryStart: Double?
    /// The watch's battery charge (0...1) at the end of the workout; see ``batteryStart``.
    public var batteryEnd: Double?
    /// The fastest stretch of each standard distance in this run, shortest distance first; `nil` until
    /// worked out (activities stored before IOS-139; ``TrainingModel/backfillBestEfforts()`` fills in
    /// the runs) and empty when there is none. An ``ActivityStore`` works it out on every write, so a value set by
    /// hand is replaced.
    public var bestEfforts: [BestEffort]?
    /// The best mean power for several durations and the steady stretches of the power (IOS-185); `nil` until worked
    /// out, or without power. An ``ActivityStore`` works it out on every write, and ``apply(_:)`` when the power,
    /// the altitude or the speed arrives, so a value set by hand is replaced.
    public var powerEfforts: PowerEfforts?
    /// The weather during the activity. `nil` means it was never read (imported before IOS-137, or from a
    /// source that has none); an empty ``Weather`` means the source had nothing.
    public var weather: Weather?
    /// The devices that supplied the heart-rate readings, the one with the most first. `nil` means they were
    /// never read (imported before they were, no heart rate, or a source that has none); an empty list means
    /// the source didn't say.
    public var heartRateSensors: [HeartRateSensor]?

    /// How much of the full charge the watch lost per hour in this workout, or `nil` when the battery
    /// wasn't recorded, the workout was shorter than 15 minutes, or the level didn't drop by at least 1%
    /// (the level moves in coarse steps, so a smaller change says little, and a rise means charging).
    public var batteryDrainPerHour: Double? {
        guard let batteryStart, let batteryEnd, duration >= 15 * 60, batteryStart - batteryEnd >= 0.01 else { return nil }
        return (batteryStart - batteryEnd) / duration * 3600
    }

    /// The time span this activity covers, from ``start`` to `start + duration`.
    ///
    /// Clamps a negative `duration` to zero rather than building an invalid `ClosedRange` (which
    /// would trap, since `ClosedRange` requires `lowerBound <= upperBound`) — malformed import
    /// data shouldn't be able to crash every caller that reads this.
    public var dateRange: ClosedRange<Date> {
        start...start.addingTimeInterval(max(duration, 0))
    }

    /// Creates a completed activity.
    ///
    /// - Parameters:
    ///   - id: A stable identifier; defaults to a new random `UUID`.
    ///   - source: Where this activity came from.
    ///   - sport: The kind of activity performed.
    ///   - start: When the activity began.
    ///   - duration: How long the activity lasted.
    ///   - distanceMeters: Total distance covered, if known.
    ///   - heartRate: Raw heart-rate samples, if any.
    ///   - speed: Raw speed samples, if any.
    ///   - elevation: Summarized elevation, if known.
    ///   - cadence: Summarized cadence, if known.
    ///   - geographicBounds: The geographic area covered, if known.
    ///   - perceivedExertion: Borg CR10 rating (1...10), if entered.
    ///   - linkedPlanID: The matched ``PlannedActivity``'s id, if already reconciled.
    ///   - scheduledPlanID: The id of the plan the workout was started from, if the source knows it.
    ///   - venue: Where the activity took place, if known.
    ///   - steps: The steps the Watch recorded for a plan-started workout; defaults to none.
    ///   - importedLoad: A load (TRIMP) carried in from a calendar export file; defaults to none.
    ///   - isCalendarImport: Whether the activity was made from a calendar export file; defaults to `false`.
    ///   - isSportEdited: Whether the athlete chose the sport and venue themselves; defaults to `false`.
    ///   - batteryStart: The watch's battery charge (0...1) at the start, if recorded.
    ///   - batteryEnd: The watch's battery charge (0...1) at the end, if recorded.
    ///   - bestEfforts: The run's best efforts; a store works these out when it writes the activity.
    ///   - powerEfforts: The power's best efforts and steady stretches; a store works these out too.
    ///   - title: The athlete's name for the activity; defaults to none.
    ///   - notes: The athlete's notes; defaults to none.
    ///   - weather: The weather during the activity; defaults to never read.
    ///   - tags: The tags the athlete chose; defaults to none chosen.
    ///   - shoeID: The pair of shoes it was done in; defaults to none.
    ///   - mapType: How its maps look; defaults to the app's default.
    ///   - heartRateSensors: The devices that measured the heart rate; defaults to never read.
    ///   - elevationSamples: Altitude over time; defaults to never worked out.
    ///   - cadenceSamples: Cadence over time; defaults to never read.
    ///   - runningDynamics: Vertical oscillation, ground contact time and stride length over time; defaults to never read.
    ///   - recordedElevation: The device's ascent and descent; defaults to none.
    ///   - powerSamples: Power over time; defaults to never read.
    ///   - powerSource: The kind of device the power came from; defaults to not recorded.
    public init(
        id: UUID = UUID(),
        source: ActivitySource,
        sport: Sport,
        venue: Venue? = nil,
        start: Date,
        duration: TimeInterval,
        distanceMeters: Double? = nil,
        heartRate: [HeartRateSample] = [],
        speed: [SpeedSample] = [],
        elevation: ElevationStats? = nil,
        cadence: CadenceStats? = nil,
        geographicBounds: GeographicBounds? = nil,
        perceivedExertion: Int? = nil,
        linkedPlanID: UUID? = nil,
        scheduledPlanID: UUID? = nil,
        steps: [ActivityStep] = [],
        importedLoad: Double? = nil,
        isCalendarImport: Bool = false,
        isSportEdited: Bool = false,
        batteryStart: Double? = nil,
        batteryEnd: Double? = nil,
        bestEfforts: [BestEffort]? = nil,
        powerEfforts: PowerEfforts? = nil,
        title: String? = nil,
        notes: String? = nil,
        weather: Weather? = nil,
        tags: [ActivityTag]? = nil,
        shoeID: UUID? = nil,
        mapType: String? = nil,
        heartRateSensors: [HeartRateSensor]? = nil,
        elevationSamples: [ElevationSample]? = nil,
        cadenceSamples: [CadenceSample]? = nil,
        recordedElevation: RecordedElevation? = nil,
        runningDynamics: RunningDynamicsSeries? = nil,
        powerSamples: [PowerSample]? = nil,
        powerSource: PowerSource? = nil
    ) {
        self.id = id
        self.source = source
        self.sport = sport
        self.venue = venue
        self.start = start
        self.duration = duration
        self.distanceMeters = distanceMeters
        self.heartRate = heartRate
        self.speed = speed
        self.elevation = elevation
        self.cadence = cadence
        self.geographicBounds = geographicBounds
        self.perceivedExertion = perceivedExertion
        self.linkedPlanID = linkedPlanID
        self.scheduledPlanID = scheduledPlanID
        self.steps = steps
        self.importedLoad = importedLoad
        self.isCalendarImport = isCalendarImport
        self.isSportEdited = isSportEdited
        self.batteryStart = batteryStart
        self.batteryEnd = batteryEnd
        self.bestEfforts = bestEfforts
        self.powerEfforts = powerEfforts
        self.title = title
        self.notes = notes
        self.weather = weather
        self.tags = tags
        self.shoeID = shoeID
        self.mapType = mapType
        self.heartRateSensors = heartRateSensors
        self.elevationSamples = elevationSamples
        self.cadenceSamples = cadenceSamples
        self.recordedElevation = recordedElevation
        self.runningDynamics = runningDynamics
        self.powerSamples = powerSamples
        self.powerSource = powerSource
    }
}

extension Activity {
    private enum CodingKeys: String, CodingKey {
        case id, source, sport, venue, start, duration, distanceMeters, heartRate, speed, elevation, cadence
        case geographicBounds, perceivedExertion, linkedPlanID, scheduledPlanID, steps, importedLoad, isCalendarImport, isSportEdited
        case batteryStart, batteryEnd, bestEfforts, powerEfforts, title, notes, weather, tags, shoeID, mapType, heartRateSensors
        case elevationSamples, cadenceSamples, recordedElevation, runningDynamics, powerSamples, powerSource
    }

    /// Decodes an activity, reading a missing `steps` as empty, and a missing imported load as none, so
    /// activities saved before those fields (MVP2-146, MVP2-107) still load. A missing `venue` reads the
    /// one an older version stored inside the sport (`indoorRunning`/`outdoorRunning`).
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        source = try container.decode(ActivitySource.self, forKey: .source)
        let storedSport = try container.decode(StoredSport.self, forKey: .sport)
        sport = storedSport.sport
        venue = try container.decodeIfPresent(Venue.self, forKey: .venue) ?? storedSport.legacyVenue
        start = try container.decode(Date.self, forKey: .start)
        duration = try container.decode(TimeInterval.self, forKey: .duration)
        distanceMeters = try container.decodeIfPresent(Double.self, forKey: .distanceMeters)
        heartRate = try container.decode([HeartRateSample].self, forKey: .heartRate)
        speed = try container.decode([SpeedSample].self, forKey: .speed)
        elevation = try container.decodeIfPresent(ElevationStats.self, forKey: .elevation)
        cadence = try container.decodeIfPresent(CadenceStats.self, forKey: .cadence)
        geographicBounds = try container.decodeIfPresent(GeographicBounds.self, forKey: .geographicBounds)
        perceivedExertion = try container.decodeIfPresent(Int.self, forKey: .perceivedExertion)
        linkedPlanID = try container.decodeIfPresent(UUID.self, forKey: .linkedPlanID)
        scheduledPlanID = try container.decodeIfPresent(UUID.self, forKey: .scheduledPlanID)
        steps = try container.decodeIfPresent([ActivityStep].self, forKey: .steps) ?? []
        importedLoad = try container.decodeIfPresent(Double.self, forKey: .importedLoad)
        isCalendarImport = try container.decodeIfPresent(Bool.self, forKey: .isCalendarImport) ?? false
        isSportEdited = try container.decodeIfPresent(Bool.self, forKey: .isSportEdited) ?? false
        batteryStart = try container.decodeIfPresent(Double.self, forKey: .batteryStart)
        batteryEnd = try container.decodeIfPresent(Double.self, forKey: .batteryEnd)
        bestEfforts = try container.decodeIfPresent([BestEffort].self, forKey: .bestEfforts)
        powerEfforts = try container.decodeIfPresent(PowerEfforts.self, forKey: .powerEfforts)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        notes = try container.decodeIfPresent(String.self, forKey: .notes)
        weather = try container.decodeIfPresent(Weather.self, forKey: .weather)
        tags = try container.decodeIfPresent([ActivityTag].self, forKey: .tags)
        shoeID = try container.decodeIfPresent(UUID.self, forKey: .shoeID)
        mapType = try container.decodeIfPresent(String.self, forKey: .mapType)
        heartRateSensors = try container.decodeIfPresent([HeartRateSensor].self, forKey: .heartRateSensors)
        elevationSamples = try container.decodeIfPresent([ElevationSample].self, forKey: .elevationSamples)
        cadenceSamples = try container.decodeIfPresent([CadenceSample].self, forKey: .cadenceSamples)
        recordedElevation = try container.decodeIfPresent(RecordedElevation.self, forKey: .recordedElevation)
        runningDynamics = try container.decodeIfPresent(RunningDynamicsSeries.self, forKey: .runningDynamics)
        powerSamples = try container.decodeIfPresent([PowerSample].self, forKey: .powerSamples)
        powerSource = try container.decodeIfPresent(PowerSource.self, forKey: .powerSource)
    }
}
