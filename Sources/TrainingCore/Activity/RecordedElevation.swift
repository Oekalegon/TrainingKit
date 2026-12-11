/// The total ascent and descent the recording device wrote into the workout, kept next to the figure
/// worked out from the route (``Activity/elevation``) so the two can be compared.
///
/// A watch measures these with its barometer, which can be wrong when the watch is covered by clothing.
public struct RecordedElevation: Sendable, Codable, Hashable {
    /// Total climbed in meters, if recorded.
    public var gainMeters: Double?
    /// Total descended in meters, if recorded.
    public var lossMeters: Double?

    /// Creates the device's elevation totals.
    ///
    /// - Parameters:
    ///   - gainMeters: Total climbed, in meters.
    ///   - lossMeters: Total descended, in meters.
    public init(gainMeters: Double?, lossMeters: Double?) {
        self.gainMeters = gainMeters
        self.lossMeters = lossMeters
    }
}
