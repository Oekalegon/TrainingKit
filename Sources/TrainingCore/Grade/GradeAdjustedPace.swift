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
    /// For the first `i` pieces, the flat-equivalent metres and the seconds of them whole, at index `i`: with the pieces in
    /// time order, a query adds the whole pieces between two indices by subtraction and only cuts the two at its ends
    /// (IOS-190).
    private let flatPrefix: [Double]
    private let secondsPrefix: [TimeInterval]
    /// The metres of the first `i` pieces as run, at index `i`, for ``averageCostFactor(from:to:)``.
    private let metersPrefix: [Double]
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
        var flatPrefix = [0.0], secondsPrefix = [0.0], metersPrefix = [0.0]
        flatPrefix.reserveCapacity(pieces.count + 1)
        secondsPrefix.reserveCapacity(pieces.count + 1)
        metersPrefix.reserveCapacity(pieces.count + 1)
        for piece in pieces {
            metersPrefix.append(metersPrefix[metersPrefix.count - 1] + piece.meters)
            flatPrefix.append(flatPrefix[flatPrefix.count - 1] + piece.meters * piece.factor)
            secondsPrefix.append(secondsPrefix[secondsPrefix.count - 1] + (piece.to - piece.from))
        }
        self.flatPrefix = flatPrefix
        self.secondsPrefix = secondsPrefix
        self.metersPrefix = metersPrefix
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

    /// How much more (above 1) or less (below 1) the ground between `from` and `to` cost than flat ground at the same
    /// speed: the equivalent flat distance over the distance run. `nil` when nothing was covered. For turning a distance run
    /// into the flat distance it was worth, as ``PaceHistory`` does (IOS-182).
    public func averageCostFactor(from: TimeInterval = 0, to: TimeInterval = .infinity) -> Double? {
        let covered = covered(from: from, to: to)
        guard covered.meters > 0, covered.flat > 0 else { return nil }
        return covered.flat / covered.meters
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
    ///
    /// The pieces lie in time order without overlap, so the ones a query touches are a run of them found by two binary
    /// searches; those inside it whole are added from the prefix sums and only the first and last are cut (IOS-190).
    private func covered(from: TimeInterval, to: TimeInterval) -> (flat: Double, seconds: TimeInterval, meters: Double) {
        // The first piece that ends after `from`, and one past the last that starts before `to`.
        let first = firstIndex { $0.to > from }
        let end = firstIndex { $0.from >= to }
        guard first < end else { return (0, 0, 0) }
        func part(_ index: Int) -> (flat: Double, seconds: TimeInterval, meters: Double) {
            let piece = pieces[index]
            let inside = min(piece.to, to) - max(piece.from, from)
            let share = inside / (piece.to - piece.from)
            return (piece.meters * piece.factor * share, inside, piece.meters * share)
        }
        let head = part(first)
        guard end - first > 1 else { return head }
        let tail = part(end - 1)
        let flat = head.flat + tail.flat + (flatPrefix[end - 1] - flatPrefix[first + 1])
        let seconds = head.seconds + tail.seconds + (secondsPrefix[end - 1] - secondsPrefix[first + 1])
        let meters = head.meters + tail.meters + (metersPrefix[end - 1] - metersPrefix[first + 1])
        return (flat, seconds, meters)
    }

    /// The index of the first piece for which `predicate` holds, where it holds for every piece from some index on; the
    /// piece count when for none.
    private func firstIndex(where predicate: (Piece) -> Bool) -> Int {
        var low = 0, high = pieces.count
        while low < high {
            let middle = (low + high) / 2
            if predicate(pieces[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}
