import Foundation

/// A micro's form against what its load role asks for (``MicroLoadRole/targetTSBZone``).
public struct CycleFormCheck: Sendable, Hashable {
    /// The day judged: the micro's last day, or race day for a taper (or race) micro with a race in it.
    public let day: Date
    /// The TSB of that day.
    public let tsb: Double
    /// The zone the load role asks for.
    public let aimedZone: TSBZone
    /// The zone ``tsb`` is in.
    public let reachedZone: TSBZone
    /// Whether the form is in the zone the role asks for.
    public var matches: Bool { aimedZone == reachedZone }

    /// Creates a form check.
    public init(day: Date, tsb: Double, aimedZone: TSBZone, reachedZone: TSBZone) {
        self.day = day
        self.tsb = tsb
        self.aimedZone = aimedZone
        self.reachedZone = reachedZone
    }
}
