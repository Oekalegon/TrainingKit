import Foundation

/// Finding a test segment on a course, and cutting one out of it (TRN-67).
extension Course {
    /// How far, in meters, a segment may stray from a course and still count as part of it: a recorded line and a drawn
    /// one of the same path are rarely closer than this.
    public static let segmentToleranceMeters = 30.0

    /// Where along this course `segment` is run, in meters from the start, or `nil` when the course doesn't contain it.
    ///
    /// The course contains the segment when it follows all of it, in the segment's direction and without leaving it,
    /// within `tolerance`. A course that passes the segment more than once gives the first pass.
    ///
    /// - Parameters:
    ///   - segment: The segment's line, in running order.
    ///   - tolerance: How far the two lines may be apart, in meters.
    public func range(
        of segment: [CoursePoint], tolerance: Double = Course.segmentToleranceMeters
    ) -> ClosedRange<Double>? {
        let line = CourseLine(points)
        let wanted = CourseLine(segment)
        guard line.length > 0, wanted.length > 0 else { return nil }
        let step = max(tolerance / 2, 1)
        var samples = stride(from: 0, to: wanted.length, by: step).map { wanted.point(at: $0) }
        samples.append(wanted.point(at: wanted.length))

        // Every place the segment's start lies on the course, earliest first: a loop can pass it and then turn off.
        for start in line.passes(of: samples[0], tolerance: tolerance) {
            var along = start
            var matched = true
            for sample in samples.dropFirst() {
                // The next sample is about `step` further on; GPS noise makes a recorded line longer than a drawn one. Never
                // backwards: at a turnaround the way back lies on the way out, and stepping back would follow that.
                let window = along...(along + 2 * step + 2 * tolerance)
                guard let next = line.nearest(to: sample, within: window), next.distance <= tolerance else {
                    matched = false
                    break
                }
                along = next.along
            }
            // A course that only touches one end would leave the matches standing still.
            if matched, along > start, along - start >= wanted.length * 0.8 - tolerance {
                return start...along
            }
        }
        return nil
    }

    /// The stretches of `segment`, in meters along it, where it is farther than `tolerance` from this course: where
    /// and how much of it the course misses (KIT-42). Looks every `tolerance / 2` meters. Empty for a segment the
    /// course covers, also one it runs the other way, which ``range(of:tolerance:)`` still refuses.
    ///
    /// - Parameters:
    ///   - segment: The segment's line.
    ///   - tolerance: How far the two lines may be apart, in meters.
    public func missedStretches(
        of segment: [CoursePoint], tolerance: Double = Course.segmentToleranceMeters
    ) -> [ClosedRange<Double>] {
        let line = CourseLine(points)
        let wanted = CourseLine(segment)
        guard wanted.length > 0 else { return [] }
        guard line.length > 0 else { return [0...wanted.length] }
        var samples = Array(stride(from: 0, to: wanted.length, by: max(tolerance / 2, 1)))
        samples.append(wanted.length)
        var missed: [ClosedRange<Double>] = []
        var open: ClosedRange<Double>?
        for along in samples {
            let nearest = line.nearest(to: wanted.point(at: along), within: 0...line.length)
            if let nearest, nearest.distance <= tolerance {
                if let open { missed.append(open) }
                open = nil
            } else {
                open = (open?.lowerBound ?? along)...along
            }
        }
        if let open { missed.append(open) }
        return missed
    }

    /// The part of the course from `start` to `end` meters along it, with points interpolated at both ends. Distances
    /// outside the course are limited to it; empty when nothing is left.
    ///
    /// - Parameters:
    ///   - start: Where the part begins, in meters from the course's start.
    ///   - end: Where it ends.
    public func section(from start: Double, to end: Double) -> [CoursePoint] {
        let line = CourseLine(points)
        let lower = max(start, 0)
        let upper = min(end, line.length)
        guard upper > lower else { return [] }
        let between = zip(line.points, line.distances).filter { $0.1 > lower && $0.1 < upper }.map(\.0)
        return [line.point(at: lower)] + between + [line.point(at: upper)]
    }
}

/// A course's valid points with the distance to each, for measuring along it.
private struct CourseLine {
    let points: [CoursePoint]
    let distances: [Double]
    var length: Double { distances.last ?? 0 }

    init(_ all: [CoursePoint]) {
        let valid = all.filter(\.hasValidCoordinate)
        var total = 0.0
        var distances: [Double] = valid.isEmpty ? [] : [0]
        for (previous, next) in zip(valid, valid.dropFirst()) {
            total += previous.distance(to: next)
            distances.append(total)
        }
        points = valid
        self.distances = distances
    }

    /// The point `along` meters from the start, limited to the line. The line must have a point.
    func point(at along: Double) -> CoursePoint {
        guard let next = distances.firstIndex(where: { $0 >= along }) else { return points[points.count - 1] }
        guard next > 0 else { return points[0] }
        let a = points[next - 1]
        let b = points[next]
        let span = distances[next] - distances[next - 1]
        let fraction = span > 0 ? (along - distances[next - 1]) / span : 0
        var altitude: Double?
        if let from = a.altitude, let to = b.altitude { altitude = from + (to - from) * fraction }
        return CoursePoint(
            latitude: a.latitude + (b.latitude - a.latitude) * fraction,
            longitude: a.longitude + (b.longitude - a.longitude) * fraction,
            altitude: altitude
        )
    }

    /// The closest place to `point` on the part of the line within `window` (meters along it).
    func nearest(to point: CoursePoint, within window: ClosedRange<Double>) -> (along: Double, distance: Double)? {
        var best: (along: Double, distance: Double)?
        for index in points.indices.dropLast()
        where distances[index + 1] >= window.lowerBound && distances[index] <= window.upperBound {
            let candidate = projection(of: point, onEdge: index, within: window)
            if best.map({ candidate.distance < $0.distance }) ?? true { best = candidate }
        }
        return best
    }

    /// For each separate time the line comes within `tolerance` of `point`, the closest place of that pass.
    func passes(of point: CoursePoint, tolerance: Double) -> [Double] {
        var found: [Double] = []
        var pass: (along: Double, distance: Double)?
        for index in points.indices.dropLast() {
            let candidate = projection(of: point, onEdge: index, within: 0...length)
            if candidate.distance <= tolerance {
                if pass.map({ candidate.distance < $0.distance }) ?? true { pass = candidate }
            } else if let ended = pass {
                found.append(ended.along)
                pass = nil
            }
        }
        if let pass { found.append(pass.along) }
        return found
    }

    /// `point` projected on the edge from `points[index]`, kept inside `window`. Flat-earth around `point`, which is
    /// good to well under a meter at these distances.
    private func projection(
        of point: CoursePoint, onEdge index: Int, within window: ClosedRange<Double>
    ) -> (along: Double, distance: Double) {
        let metersPerDegree = CoursePoint.earthRadius * .pi / 180
        let cosine = cos(point.latitude * .pi / 180)
        func plane(_ other: CoursePoint) -> (x: Double, y: Double) {
            ((other.longitude - point.longitude) * cosine * metersPerDegree,
             (other.latitude - point.latitude) * metersPerDegree)
        }
        let a = plane(points[index])
        let b = plane(points[index + 1])
        let (dx, dy) = (b.x - a.x, b.y - a.y)
        let squared = dx * dx + dy * dy
        var fraction = squared > 0 ? min(max(-(a.x * dx + a.y * dy) / squared, 0), 1) : 0
        let span = distances[index + 1] - distances[index]
        if span > 0 {
            let lower = min(max((window.lowerBound - distances[index]) / span, 0), 1)
            let upper = min(max((window.upperBound - distances[index]) / span, 0), 1)
            fraction = min(max(fraction, lower), upper)
        }
        return (distances[index] + span * fraction, hypot(a.x + dx * fraction, a.y + dy * fraction))
    }
}
