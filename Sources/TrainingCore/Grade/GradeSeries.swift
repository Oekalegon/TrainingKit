import Foundation

/// The grade along an activity: its altitude against the distance covered, worked out for each stretch between
/// pauses (IOS-181; moved here from the app's elevation card, IOS-130).
///
/// The grade is taken over ``window`` metres of horizontal distance around a point, cut off at the ends of its stretch,
/// and reads 0 over less than ``step`` metres. A wide window keeps a barometer or GPS wobble of a metre or two from
/// reading as slope, and never reaches across a pause, where the altitude can jump.
public struct GradeSeries: Sendable, Equatable {
    /// The horizontal distance, in metres, a grade is taken over.
    public static let window = 50.0
    /// The least distance, in metres, a grade is read from.
    public static let step = 10.0

    /// The altitude against the distance for one stretch between pauses.
    public struct Stretch: Sendable, Equatable {
        /// Metres covered, in order.
        public var distances: [Double] = []
        /// The altitude, in metres, at each distance.
        public var altitudes: [Double] = []
        /// Seconds since the activity began, at each distance.
        public var elapsed: [TimeInterval] = []

        /// Creates a stretch from its readings, which must be of equal length and in order.
        public init(distances: [Double] = [], altitudes: [Double] = [], elapsed: [TimeInterval] = []) {
            self.distances = distances
            self.altitudes = altitudes
            self.elapsed = elapsed
        }

        /// The altitude at `distance`, interpolated and held at the ends.
        public func altitude(at distance: Double) -> Double {
            var low = 0, high = distances.count - 1
            while low < high {
                let middle = (low + high) / 2
                if distances[middle] < distance { low = middle + 1 } else { high = middle }
            }
            guard low > 0, distances[low] > distance else { return altitudes[low] }
            let share = (distance - distances[low - 1]) / (distances[low] - distances[low - 1])
            return altitudes[low - 1] + (altitudes[low] - altitudes[low - 1]) * share
        }

        /// The grade, as a fraction, over `window` metres (``GradeSeries/window`` unless given) around `distance`, cut off at
        /// the stretch's ends; 0 for less than ``GradeSeries/step`` metres, too little to say.
        public func grade(around distance: Double, window: Double = GradeSeries.window) -> Double {
            guard let start = distances.first, let end = distances.last else { return 0 }
            let from = max(distance - window / 2, start), to = min(distance + window / 2, end)
            guard to - from >= GradeSeries.step else { return 0 }
            return (altitude(at: to) - altitude(at: from)) / (to - from)
        }

        /// Whether `seconds` into the activity lies within the stretch, allowing half a sample window at each end.
        func covers(elapsed seconds: TimeInterval) -> Bool {
            guard let first = elapsed.first, let last = elapsed.last else { return false }
            let reach = ElevationSample.windowSeconds
            return seconds >= first - reach && seconds <= last + reach
        }
    }

    /// One stretch for each unbroken run of altitude readings, in time order.
    public let stretches: [Stretch]

    /// Creates a series from stretches already worked out.
    public init(stretches: [Stretch]) {
        self.stretches = stretches
    }

    /// The grade series of `activity`, or `nil` without altitude readings or without speed readings to say how far it went.
    public init?(activity: Activity) {
        let track = ElapsedDistanceTrack(speed: activity.speed, start: activity.start)
        self.init(elevation: activity.elevationSamples ?? [], start: activity.start, track: track)
    }

    init?(elevation: [ElevationSample], start: Date, track: ElapsedDistanceTrack) {
        let samples = elevation.filter { $0.meters.isFinite && $0.time >= start }.sorted { $0.time < $1.time }
        guard samples.count > 1, !track.isEmpty else { return nil }
        let elapsed = samples.map { $0.time.timeIntervalSince(start) }
        let gap = ElapsedDistanceTrack.gapThreshold(ofElapsed: elapsed)
        var stretches = [Stretch()]
        for index in elapsed.indices {
            if index > 0, elapsed[index] - elapsed[index - 1] > gap { stretches.append(Stretch()) }
            guard let distance = track.meters(atElapsed: elapsed[index]) else { continue }
            stretches[stretches.count - 1].distances.append(distance)
            stretches[stretches.count - 1].altitudes.append(samples[index].meters)
            stretches[stretches.count - 1].elapsed.append(elapsed[index])
        }
        self.stretches = stretches.filter { !$0.distances.isEmpty }
    }

    /// The grade, as a fraction, around the moment `seconds` into the activity, `distance` metres along; 0 where no
    /// stretch has altitude readings.
    ///
    /// - Parameter window: The horizontal distance, in metres, to take it over; ``window`` by default.
    public func grade(atElapsed seconds: TimeInterval, distance: Double, window: Double = GradeSeries.window) -> Double {
        guard let stretch = stretches.first(where: { $0.covers(elapsed: seconds) }) else { return 0 }
        return stretch.grade(around: distance, window: window)
    }
}
