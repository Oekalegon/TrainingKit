import Foundation

/// One weekly fit of the personal grade-cost curve, as kept on the profile (IOS-189).
///
/// Every fit is kept, also one that wasn't better than the standard curve, because the curve in effect is decided from
/// two fits in a row (see ``AthleteProfile/gradeCostSettings``).
public struct GradeCostFitRecord: Sendable, Codable, Hashable {
    /// The day the fit was made.
    public var date: Date
    /// The fitted scale for a climb.
    public var uphillScale: Double
    /// The fitted scale for a descent.
    public var downhillScale: Double
    /// How fast heart rate follows rising effort, in seconds.
    public var riseSeconds: Double
    /// How fast heart rate follows falling effort, in seconds.
    public var fallSeconds: Double
    /// The seconds on steep climbs the fit rests on.
    public var uphillSeconds: TimeInterval
    /// The seconds on steep descents the fit rests on.
    public var downhillSeconds: TimeInterval
    /// How many runs the fit used.
    public var runCount: Int
    /// Whether it predicted held-back heart rate clearly better than the standard curve.
    public var isBetter: Bool

    /// Creates a record from its values.
    public init(
        date: Date, uphillScale: Double, downhillScale: Double, riseSeconds: Double, fallSeconds: Double,
        uphillSeconds: TimeInterval, downhillSeconds: TimeInterval, runCount: Int, isBetter: Bool
    ) {
        self.date = date
        self.uphillScale = uphillScale
        self.downhillScale = downhillScale
        self.riseSeconds = riseSeconds
        self.fallSeconds = fallSeconds
        self.uphillSeconds = uphillSeconds
        self.downhillSeconds = downhillSeconds
        self.runCount = runCount
        self.isBetter = isBetter
    }

    /// Creates a record from the fit `fit` made on `date`.
    public init(date: Date, fit: GradeCostFitter.Fit) {
        self.date = date
        uphillScale = fit.uphillScale
        downhillScale = fit.downhillScale
        riseSeconds = fit.riseSeconds
        fallSeconds = fit.fallSeconds
        uphillSeconds = fit.uphillSeconds
        downhillSeconds = fit.downhillSeconds
        runCount = fit.runCount
        isBetter = fit.isBetter
    }
}
