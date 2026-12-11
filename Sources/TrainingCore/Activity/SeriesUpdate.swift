import Foundation

/// Series to set on a stored activity; a `nil` field leaves what is stored.
public struct SeriesUpdate: Sendable, Hashable {
    /// The elevation series.
    public var elevationSamples: [ElevationSample]?
    /// The cadence series.
    public var cadenceSamples: [CadenceSample]?
    /// Vertical oscillation, ground contact time and stride length.
    public var runningDynamics: RunningDynamicsSeries?
    /// The device's own ascent and descent.
    public var recordedElevation: RecordedElevation?

    /// Creates an update.
    ///
    /// - Parameters:
    ///   - elevationSamples: The elevation series.
    ///   - cadenceSamples: The cadence series.
    ///   - runningDynamics: The running-dynamics series.
    ///   - recordedElevation: The device's ascent and descent.
    public init(
        elevationSamples: [ElevationSample]? = nil, cadenceSamples: [CadenceSample]? = nil,
        runningDynamics: RunningDynamicsSeries? = nil, recordedElevation: RecordedElevation? = nil
    ) {
        self.elevationSamples = elevationSamples
        self.cadenceSamples = cadenceSamples
        self.runningDynamics = runningDynamics
        self.recordedElevation = recordedElevation
    }

    /// Whether the update sets nothing.
    public var isEmpty: Bool {
        elevationSamples == nil && cadenceSamples == nil && runningDynamics == nil && recordedElevation == nil
    }
}
