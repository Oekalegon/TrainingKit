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

/// A personal curve and the day it takes effect: the outcome of two agreeing weekly fits.
public struct GradeCostSettings: Sendable, Equatable {
    /// The first day the curve applies.
    public let effectiveDate: Date
    /// The curve; the standard one when a personal curve has stopped being better.
    public let model: PersonalGradeCostModel
}

extension AthleteProfile {
    /// The most weekly fits kept: three years.
    public static let maximumGradeCostFits = 156
    /// How far, as a scale, two fits may differ and still agree.
    public static let gradeCostAgreement = 0.05

    /// The curves that took effect, oldest first, worked out from ``gradeCostFits`` (IOS-189).
    ///
    /// A personal curve takes effect on the date of the second of two fits in a row that were both better than the
    /// standard curve and whose scales are within ``gradeCostAgreement``; it is their mean. It goes back to the standard
    /// curve after two fits in a row that were not better. In between, whatever was in effect stays, so a single odd week
    /// (heat, illness) changes nothing.
    public var gradeCostSettings: [GradeCostSettings] {
        let fits = gradeCostFits.sorted { $0.date < $1.date }
        var result: [GradeCostSettings] = []
        var current = PersonalGradeCostModel()
        for index in fits.indices.dropFirst() {
            let (previous, latest) = (fits[index - 1], fits[index])
            var next: PersonalGradeCostModel?
            if previous.isBetter, latest.isBetter,
                abs(previous.uphillScale - latest.uphillScale) <= Self.gradeCostAgreement,
                abs(previous.downhillScale - latest.downhillScale) <= Self.gradeCostAgreement
            {
                next = PersonalGradeCostModel(
                    uphillScale: (previous.uphillScale + latest.uphillScale) / 2,
                    downhillScale: (previous.downhillScale + latest.downhillScale) / 2)
            } else if !previous.isBetter, !latest.isBetter {
                next = PersonalGradeCostModel()
            }
            if let next, next != current {
                current = next
                result.append(GradeCostSettings(effectiveDate: latest.date, model: next))
            }
        }
        return result
    }

    /// The grade-cost curve in effect on `date`: the latest of ``gradeCostSettings`` on or before it, else the standard
    /// curve. A run keeps the curve of its own day, so the GAP it was shown with doesn't change when a new curve arrives.
    public func gradeCostModel(asOf date: Date) -> PersonalGradeCostModel {
        gradeCostSettings.last { $0.effectiveDate <= date }?.model ?? PersonalGradeCostModel()
    }
}
