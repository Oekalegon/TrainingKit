import Foundation

/// How much more (or less) a slope costs to run than flat ground, as a factor on the flat cost (IOS-181).
///
/// The factor turns a speed on a slope into the flat speed that takes the same effort: *grade-adjusted speed* is the
/// actual speed times the factor, and grade-adjusted pace the actual pace divided by it. A factor of 1.5 means a metre
/// uphill costs as much as one and a half metres on the flat.
///
/// A protocol so that a curve fitted to the athlete's own runs can replace ``StandardGradeCostModel`` later.
public protocol GradeCostModel: Sendable {
    /// The cost of a metre at `grade`, relative to a metre on flat ground.
    ///
    /// - Parameter grade: The slope as a fraction of the horizontal distance: 0.10 is a 10 % climb, −0.10 a 10 % descent.
    /// - Returns: The cost factor; 1 on the flat, above 1 for a climb.
    func costFactor(atGrade grade: Double) -> Double
}

/// The standard curve: Minetti's energy cost uphill and a damped curve downhill.
///
/// - Uphill (grade ≥ 0): Minetti et al. (2002), the energy cost of running on a treadmill,
///   `C(i) = 155.4 i⁵ − 30.4 i⁴ − 43.3 i³ + 46.3 i² + 19.5 i + 3.6` in J/kg/m, divided by the flat cost.
/// - Downhill: a parabola through the points of Strava's 2017 heart-rate model, `1 + 14.81·i·(i + 0.18)`: lowest, 0.88,
///   at −9 %, and back to 1 at −18 %. Steeper than that the factor stays 1: how fast anyone runs down depends on the
///   terrain, not on the energy saved.
/// - The grade is clamped to ±30 %; steeper ground is scrambling, which neither study covers.
///
/// Meant for running and trail running. Walking and hiking have other curves.
public struct StandardGradeCostModel: GradeCostModel, Equatable {
    /// The steepest grade, as a fraction, the factor is worked out for.
    public static let maximumGrade = 0.30
    /// The downhill grade, as a fraction, past which a descent earns no credit.
    public static let creditEndsAtGrade = -0.18

    /// Creates the standard model.
    public init() {}

    public func costFactor(atGrade grade: Double) -> Double {
        guard grade.isFinite else { return 1 }
        let grade = min(max(grade, -Self.maximumGrade), Self.maximumGrade)
        if grade >= 0 { return Self.minettiCost(grade) / Self.minettiCost(0) }
        if grade <= Self.creditEndsAtGrade { return 1 }
        return 1 + 14.81 * grade * (grade + 0.18)
    }

    /// Minetti's energy cost of running at `grade`, in J/kg/m.
    private static func minettiCost(_ i: Double) -> Double {
        let i2 = i * i, i3 = i2 * i, i4 = i3 * i, i5 = i4 * i
        return 155.4 * i5 - 30.4 * i4 - 43.3 * i3 + 46.3 * i2 + 19.5 * i + 3.6
    }
}
