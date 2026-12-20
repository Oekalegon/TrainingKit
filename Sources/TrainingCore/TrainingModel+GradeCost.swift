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
    /// reading anything. A fit that can't be made (too few runs with heart rate and altitude) is not recorded, but the
    /// attempt is remembered until the app is relaunched, so the runs aren't read again after every import. The curve in effect is then ``AthleteProfile/gradeCostModel(asOf:)``.
    ///
    /// A stored fit made by an older ``GradeCostFitter/version`` (one that read grade over 50 m and so counted a barometer
    /// wobble as steep ground, 2026-12-20) is dropped first, and the week's wait doesn't apply while there were any, so
    /// the athlete gets a fit from the current method at once. Once the fit is current this happens only when the version
    /// is raised again.
    ///
    /// - Parameter today: The day to fit for.
    /// - Returns: Whether a fit was recorded.
    /// - Throws: Whatever the activity read or the profile save throws.
    @discardableResult
    public func updateGradeCostFit(asOf today: Date = .now) async throws -> Bool {
        if athlete.gradeCostFits.contains(where: { !$0.isCurrent }) {
            try await updateAthlete(asOf: today) { athlete in
                var result = athlete
                result.gradeCostFits.removeAll { !$0.isCurrent }
                return result
            }
        }
        let interval = Double(Self.gradeCostFitIntervalDays) * 86_400
        let last = (athlete.gradeCostFits.map(\.date) + [lastGradeCostAttempt].compactMap { $0 }).max()
        if let last, today.timeIntervalSince(last) < interval { return false }
        lastGradeCostAttempt = today
        let from = today.addingTimeInterval(-Double(Self.gradeCostWindowDays) * 86_400)
        let stored: [Activity]
        do {
            stored = try await stores.activityStore.activities(in: from...today)
        } catch {
            // A failed read is not an attempt: the next refresh may try again.
            lastGradeCostAttempt = nil
            throw error
        }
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
