import Foundation

/// A stored activity that is missing series, as ``ActivityStore/activitiesMissingSeries()`` lists it.
public struct MissingSeries: Sendable, Hashable {
    /// The activity.
    public var activityID: UUID
    /// Where it came from.
    public var source: ActivitySource
    /// When it started.
    public var start: Date
    /// Whether ``Activity/elevationSamples`` was never worked out.
    public var lacksElevation: Bool
    /// Whether ``Activity/cadenceSamples`` was never read.
    public var lacksCadence: Bool

    /// Creates an entry.
    ///
    /// - Parameters:
    ///   - activityID: The activity.
    ///   - source: Where it came from.
    ///   - start: When it started.
    ///   - lacksElevation: Whether the elevation series is missing.
    ///   - lacksCadence: Whether the cadence series is missing.
    public init(activityID: UUID, source: ActivitySource, start: Date, lacksElevation: Bool, lacksCadence: Bool) {
        self.activityID = activityID
        self.source = source
        self.start = start
        self.lacksElevation = lacksElevation
        self.lacksCadence = lacksCadence
    }
}

/// Series to set on a stored activity; a `nil` field leaves what is stored.
public struct SeriesUpdate: Sendable, Hashable {
    /// The elevation series.
    public var elevationSamples: [ElevationSample]?
    /// The cadence series.
    public var cadenceSamples: [CadenceSample]?
    /// The device's own ascent and descent.
    public var recordedElevation: RecordedElevation?

    /// Creates an update.
    ///
    /// - Parameters:
    ///   - elevationSamples: The elevation series.
    ///   - cadenceSamples: The cadence series.
    ///   - recordedElevation: The device's ascent and descent.
    public init(
        elevationSamples: [ElevationSample]? = nil, cadenceSamples: [CadenceSample]? = nil,
        recordedElevation: RecordedElevation? = nil
    ) {
        self.elevationSamples = elevationSamples
        self.cadenceSamples = cadenceSamples
        self.recordedElevation = recordedElevation
    }
}

extension Activity {
    /// Sets the series in `update`, and the ``elevation`` and ``cadence`` summaries that follow from them.
    ///
    /// - Parameter update: The series to set.
    public mutating func apply(_ update: SeriesUpdate) {
        if let samples = update.elevationSamples {
            elevationSamples = samples
            elevation = ElevationStats(samples: samples) ?? elevation
        }
        if let samples = update.cadenceSamples {
            cadenceSamples = samples
            cadence = CadenceStats(samples: samples) ?? cadence
        }
        if let recorded = update.recordedElevation {
            recordedElevation = recorded
        }
    }
}
