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
    /// Whether ``Activity/runningDynamics`` was never read.
    public var lacksRunningDynamics: Bool
    /// Whether ``Activity/powerSamples`` was never read, or has readings but no ``Activity/powerSource`` (IOS-184).
    public var lacksPower: Bool

    /// Creates an entry.
    ///
    /// - Parameters:
    ///   - activityID: The activity.
    ///   - source: Where it came from.
    ///   - start: When it started.
    ///   - lacksElevation: Whether the elevation series is missing.
    ///   - lacksCadence: Whether the cadence series is missing.
    ///   - lacksRunningDynamics: Whether the running-dynamics series are missing.
    ///   - lacksPower: Whether the power series is missing.
    public init(
        activityID: UUID, source: ActivitySource, start: Date, lacksElevation: Bool, lacksCadence: Bool,
        lacksRunningDynamics: Bool = false, lacksPower: Bool = false
    ) {
        self.activityID = activityID
        self.source = source
        self.start = start
        self.lacksElevation = lacksElevation
        self.lacksCadence = lacksCadence
        self.lacksRunningDynamics = lacksRunningDynamics
        self.lacksPower = lacksPower
    }
}
