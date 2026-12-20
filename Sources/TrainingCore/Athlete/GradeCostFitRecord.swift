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
    /// The error, in bpm, of the heart rate predicted for the held-back runs with the standard curve; `nil` on a record
    /// made before the errors were kept.
    public var standardError: Double?
    /// The same with the fitted scales; `nil` on a record made before the errors were kept.
    public var personalError: Double?

    /// The ``GradeCostFitter/version`` that made the fit; `nil` for a fit made before versions were kept.
    public var method: Int?

    /// Whether the fit was made by the current fitting method. An older one is dropped, and refitted, by
    /// ``TrainingModel/updateGradeCostFit(asOf:)``.
    public var isCurrent: Bool { (method ?? 0) >= GradeCostFitter.version }

    /// Whether a fitted scale ended at the edge of its range, which says the fit chased noise; such a fit is never ``isBetter``.
    public var reachesLimit: Bool {
        GradeCostFitter.isAtLimit(scale: uphillScale, seconds: uphillSeconds)
            || GradeCostFitter.isAtLimit(scale: downhillScale, seconds: downhillSeconds)
    }

    /// How much lower the fitted curve's error was than the standard curve's, as a fraction (0.05 is 5 % lower, negative
    /// is worse); `nil` without both errors, or when the standard curve's is zero or not finite.
    public var improvement: Double? {
        guard let standardError, let personalError, standardError.isFinite, personalError.isFinite, standardError > 0
        else { return nil }
        return 1 - personalError / standardError
    }

    /// Creates a record from its values.
    public init(
        date: Date, uphillScale: Double, downhillScale: Double, riseSeconds: Double, fallSeconds: Double,
        uphillSeconds: TimeInterval, downhillSeconds: TimeInterval, runCount: Int, isBetter: Bool,
        standardError: Double? = nil, personalError: Double? = nil, method: Int? = GradeCostFitter.version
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
        self.standardError = standardError
        self.personalError = personalError
        self.method = method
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
        standardError = fit.standardError
        personalError = fit.personalError
        method = GradeCostFitter.version
    }
}
