import Foundation

/// A personal curve and the day it takes effect: the outcome of two agreeing weekly fits.
public struct GradeCostSettings: Sendable, Equatable {
    /// The first day the curve applies.
    public let effectiveDate: Date
    /// The curve; the standard one when a personal curve has stopped being better.
    public let model: PersonalGradeCostModel
}
