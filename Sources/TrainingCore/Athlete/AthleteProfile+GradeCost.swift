import Foundation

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
        // Two fits are needed for any curve, so most athletes (and every call before the second fit) skip the work: this
        // runs once per activity wherever grade-adjusted pace is computed.
        guard gradeCostFits.count >= 2 else { return PersonalGradeCostModel() }
        return gradeCostSettings.last { $0.effectiveDate <= date }?.model ?? PersonalGradeCostModel()
    }
}
