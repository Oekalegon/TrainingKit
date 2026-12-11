import Foundation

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
