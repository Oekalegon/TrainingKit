import Foundation

/// An activity's distance and time weighed by how steep the ground was (IOS-181): the *equivalent flat distance* and
/// the grade-adjusted pace over the whole run or any stretch of it (a split, a step).
///
/// A stretch's equivalent flat distance is `Σ dᵢ · f(gradeᵢ)` over the pieces between speed readings, each at the grade
/// around its middle, and its grade-adjusted speed is that distance over the time spent moving. Never the average of
/// per-reading adjusted speeds, which would weight slow stretches wrongly. Pieces without altitude count as flat.
public struct GradeAdjustedPace: Sendable, Equatable {
    /// A hilly run climbed at least this many metres per kilometre on average (decided 2026-12-14); grade-adjusted pace is
    /// shown only for those, since on flat runs it is almost the pace itself.
    public static let hillyMetersPerKilometer = 10.0

    private struct Piece: Equatable, Sendable {
        let from: TimeInterval
        let to: TimeInterval
        let meters: Double
        let factor: Double
    }

    private let pieces: [Piece]
    /// The metres climbed, from the activity's altitude.
    public let climbedMeters: Double
    /// The metres covered, from its speed readings.
    public let totalMeters: Double

    /// The grade-adjusted pace of `activity`, or `nil` unless it is a run with speed and altitude readings.
    ///
    /// - Parameters:
    ///   - activity: The completed activity; only running counts (trail running is a running venue).
    ///   - model: The cost curve; the standard one by default.
    public init?(activity: Activity, model: some GradeCostModel = StandardGradeCostModel()) {
        guard activity.sport == .running else { return nil }
        let track = ElapsedDistanceTrack(speed: activity.speed, start: activity.start)
        guard let series = GradeSeries(elevation: activity.elevationSamples ?? [], start: activity.start, track: track)
        else { return nil }
        let gap = ElapsedDistanceTrack.gapThreshold(ofElapsed: track.elapsed)
        var pieces: [Piece] = []
        for index in track.elapsed.indices.dropFirst() {
            let (from, to) = (track.elapsed[index - 1], track.elapsed[index])
            let meters = track.meters[index] - track.meters[index - 1]
            guard to > from, to - from <= gap else { continue }
            let middle = (track.meters[index] + track.meters[index - 1]) / 2
            let grade = series.grade(atElapsed: (from + to) / 2, distance: middle)
            pieces.append(Piece(from: from, to: to, meters: meters, factor: model.costFactor(atGrade: grade)))
        }
        self.pieces = pieces
        totalMeters = track.totalMeters
        climbedMeters = (activity.elevation ?? ElevationStats(samples: activity.elevationSamples ?? []))?.gainMeters ?? 0
    }

    /// Whether the run climbed enough, per kilometre, for grade-adjusted pace to be worth showing.
    public var isHilly: Bool {
        totalMeters > 0 && climbedMeters / (totalMeters / 1000) >= Self.hillyMetersPerKilometer
    }

    /// The equivalent flat distance, in metres, between `from` and `to` seconds into the activity; the whole run for no bounds.
    public func equivalentFlatMeters(from: TimeInterval = 0, to: TimeInterval = .infinity) -> Double {
        covered(from: from, to: to).flat
    }

    /// The seconds spent moving between `from` and `to` seconds into the activity; pauses don't count.
    public func movingSeconds(from: TimeInterval = 0, to: TimeInterval = .infinity) -> TimeInterval {
        covered(from: from, to: to).seconds
    }

    /// The grade-adjusted speed, in metres per second, between `from` and `to`; `nil` when nothing was covered.
    public func speed(from: TimeInterval = 0, to: TimeInterval = .infinity) -> Double? {
        let covered = covered(from: from, to: to)
        guard covered.seconds > 0, covered.flat > 0 else { return nil }
        return covered.flat / covered.seconds
    }

    /// The grade-adjusted pace, in seconds per kilometre, between `from` and `to`; `nil` when nothing was covered.
    public func secondsPerKilometer(from: TimeInterval = 0, to: TimeInterval = .infinity) -> Double? {
        speed(from: from, to: to).map { 1000 / $0 }
    }

    /// The metres (as run and flat-equivalent) and moving seconds of the pieces within the bounds, a piece cut
    /// by a bound counting in proportion to the time inside it.
    private func covered(from: TimeInterval, to: TimeInterval) -> (flat: Double, seconds: TimeInterval) {
        var flat = 0.0, seconds = 0.0
        for piece in pieces where piece.to > from && piece.from < to {
            let inside = min(piece.to, to) - max(piece.from, from)
            let share = inside / (piece.to - piece.from)
            flat += piece.meters * piece.factor * share
            seconds += inside
        }
        return (flat, seconds)
    }
}
