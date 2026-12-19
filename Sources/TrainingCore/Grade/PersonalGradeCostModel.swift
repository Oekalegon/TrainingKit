import Foundation

/// The standard grade-cost curve with the athlete's own uphill and downhill scales (IOS-189).
///
/// People differ, mostly on steep climbs and on descents, so the curve is not drawn afresh: the factor's distance from
/// the flat cost is scaled. A climb the standard curve prices at 1.5 and an uphill scale of 1.1 costs 1.55; a descent
/// at 0.88 and a downhill scale of 0.9 costs 0.892. The flat cost stays 1, and a scale of 1 is the standard curve.
public struct PersonalGradeCostModel: GradeCostModel, Equatable {
    /// The lowest and highest a scale may be: a gentle adjustment of the standard curve, not another curve.
    public static let scaleRange: ClosedRange<Double> = 0.8...1.2

    /// The curve being adjusted.
    public let base: StandardGradeCostModel
    /// The scale on the cost above the flat cost, for a climb.
    public let uphillScale: Double
    /// The scale on the saving below the flat cost, for a descent.
    public let downhillScale: Double

    /// Creates the model; the scales are held to ``scaleRange``, and one that isn't a number counts as 1.
    ///
    /// - Parameters:
    ///   - uphillScale: The scale for a climb; 1 is the standard curve.
    ///   - downhillScale: The scale for a descent; 1 is the standard curve.
    public init(uphillScale: Double = 1, downhillScale: Double = 1) {
        base = StandardGradeCostModel()
        self.uphillScale = Self.clamped(uphillScale)
        self.downhillScale = Self.clamped(downhillScale)
    }

    private static func clamped(_ scale: Double) -> Double {
        scale.isFinite ? min(max(scale, scaleRange.lowerBound), scaleRange.upperBound) : 1
    }

    public func costFactor(atGrade grade: Double) -> Double {
        let standard = base.costFactor(atGrade: grade)
        guard grade.isFinite else { return standard }
        return 1 + (standard - 1) * (grade >= 0 ? uphillScale : downhillScale)
    }
}
