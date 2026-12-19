import Foundation

extension TrainingModel {
    /// How many days of runs a fit looks back over: twelve weeks.
    public static let gradeCostWindowDays = 84
    /// The days between two fits.
    public static let gradeCostFitIntervalDays = 7

    /// Fits the personal grade-cost curve to the last twelve weeks of runs and keeps the result on the profile (IOS-189),
    /// at most once a week.
    ///
    /// Reads the stored runs with their samples, which is why it waits a week between fits and checks that before
    /// reading anything. A fit that can't be made (too few runs with heart rate and altitude) is not recorded, so the
    /// next refresh tries again. The curve in effect is then ``AthleteProfile/gradeCostModel(asOf:)``.
    ///
    /// - Parameter today: The day to fit for.
    /// - Returns: Whether a fit was recorded.
    /// - Throws: Whatever the activity read or the profile save throws.
    @discardableResult
    public func updateGradeCostFit(asOf today: Date = .now) async throws -> Bool {
        if let last = athlete.gradeCostFits.map(\.date).max(),
            today.timeIntervalSince(last) < Double(Self.gradeCostFitIntervalDays) * 86_400
        {
            return false
        }
        let from = today.addingTimeInterval(-Double(Self.gradeCostWindowDays) * 86_400)
        let stored = try await stores.activityStore.activities(in: from...today)
        // The fit is a few seconds of arithmetic on twelve weeks of runs, so it runs off the main actor.
        let fit = await Task.detached(priority: .utility) {
            let runs = stored.filter { $0.sport == .running }
                .sorted { $0.start < $1.start }
                .compactMap { GradeCostFitter.Run(activity: $0) }
            return GradeCostFitter().fit(runs: runs)
        }.value
        guard let fit else { return false }
        return try await updateAthlete(asOf: today) { athlete in
            var result = athlete
            result.gradeCostFits.append(GradeCostFitRecord(date: today, fit: fit))
            result.gradeCostFits = Array(result.gradeCostFits.sorted { $0.date < $1.date }.suffix(AthleteProfile.maximumGradeCostFits))
            return result
        }
    }
}
