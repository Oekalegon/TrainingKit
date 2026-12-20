import Foundation

/// Fits the athlete's own uphill and downhill scales of the grade-cost curve from heart rate (IOS-189;
/// `docs/design/personal-gap-curve.md`).
///
/// Heart rate is the signal because, unlike Apple's running power, it isn't computed from pace and grade. Its problem is
/// the lag: it follows effort with a delay, so on rolling ground it always shows the last few hundred metres. So heart
/// rate is modelled as a delayed response to effort: a latent heart rate `h` moves toward a steady target
/// `b · effort + offset + drift · hours` with a time constant `τ` (one for rising, one for falling), where the effort is
/// the speed times the grade-cost factor (the flat speed that takes the same effort). Every second of every run is used,
/// including rolling terrain, and the lag is a fitted number.
///
/// The fit is used only when it predicts the heart rate of runs held back from the fit clearly better than the standard
/// curve does (see ``Fit/isBetter``), and a scale is only fitted with enough time at its grades. Every number here is a
/// starting value of ours, tried on made-up runs and not yet tuned on real ones.
public struct GradeCostFitter: Sendable {
    /// One step of a run: how long it lasted and what was measured.
    public struct Step: Sendable, Equatable {
        /// Seconds since the run began at the step's end.
        public let elapsed: TimeInterval
        /// How long the step lasted, in seconds.
        public let duration: TimeInterval
        /// The speed in metres per second.
        public let speed: Double
        /// The grade, as a fraction.
        public let grade: Double
        /// The mean heart rate over the step, in beats per minute.
        public let heartRate: Double

        /// Creates a step.
        public init(elapsed: TimeInterval, duration: TimeInterval, speed: Double, grade: Double, heartRate: Double) {
            self.elapsed = elapsed
            self.duration = duration
            self.speed = speed
            self.grade = grade
            self.heartRate = heartRate
        }
    }

    /// A run as steps of about five seconds, in order, with the moving ones that have a heart rate.
    public struct Run: Sendable, Equatable {
        /// The steps.
        public let steps: [Step]

        /// Creates a run from its steps.
        public init(steps: [Step]) { self.steps = steps }

        /// The seconds spent on a climb steeper than ``GradeCostFitter/steepGrade``.
        var steepUphillSeconds: TimeInterval { steps.filter { $0.grade > GradeCostFitter.steepGrade }.reduce(0) { $0 + $1.duration } }
        /// The seconds spent on a descent steeper than ``GradeCostFitter/steepGrade``.
        var steepDownhillSeconds: TimeInterval { steps.filter { $0.grade < -GradeCostFitter.steepGrade }.reduce(0) { $0 + $1.duration } }
    }

    /// What a fit found.
    public struct Fit: Sendable, Equatable {
        /// The uphill scale; 1 when there wasn't enough time on steep climbs to fit one.
        public let uphillScale: Double
        /// The downhill scale; 1 when there wasn't enough time on steep descents to fit one.
        public let downhillScale: Double
        /// How fast the heart rate follows rising effort, in seconds.
        public let riseSeconds: Double
        /// How fast it follows falling effort, in seconds.
        public let fallSeconds: Double
        /// The root-mean-square error, in bpm, of the heart rate predicted for the held-back runs with the standard curve.
        public let standardError: Double
        /// The same with the fitted scales.
        public let personalError: Double
        /// The seconds on steep climbs and steep descents the fit rests on.
        public let uphillSeconds: TimeInterval
        /// See ``uphillSeconds``.
        public let downhillSeconds: TimeInterval
        /// How many runs the fit used, those held back included.
        public let runCount: Int

        /// Whether the fitted curve predicts the held-back heart rate clearly better than the standard one: its error
        /// at least ``GradeCostFitter/requiredImprovement`` lower. Only then should the curve be used.
        ///
        /// Never when a fitted scale ended at the edge of its range (``reachesLimit``): that is a search chasing noise, not a
        /// finding.
        public var isBetter: Bool {
            !reachesLimit && personalError <= standardError * (1 - GradeCostFitter.requiredImprovement)
        }

        /// Whether a scale that was fitted ended at the edge of the range scales are held to.
        public var reachesLimit: Bool {
            GradeCostFitter.isAtLimit(scale: uphillScale, seconds: uphillSeconds)
                || GradeCostFitter.isAtLimit(scale: downhillScale, seconds: downhillSeconds)
        }

        /// The model of the fitted scales.
        public var model: PersonalGradeCostModel {
            PersonalGradeCostModel(uphillScale: uphillScale, downhillScale: downhillScale)
        }
    }

    /// Whether `scale`, fitted from `seconds` on steep ground, sits at the edge of the range scales are held to.
    static func isAtLimit(scale: Double, seconds: TimeInterval) -> Bool {
        let range = PersonalGradeCostModel.scaleRange
        return seconds >= minimumSteepSeconds && (scale <= range.lowerBound + 0.005 || scale >= range.upperBound - 0.005)
    }

    /// The version of the fitting method, raised whenever a change makes fits made before it untrustworthy. Stored on every
    /// ``GradeCostFitRecord`` (see ``GradeCostFitRecord/isCurrent``).
    ///
    /// - 2: grade is read over 150 m, not 50 m, and a scale at the edge of its range is never better (2026-12-20). A fit
    ///   without a version was made before this.
    public static let version = 2

    /// A grade steeper than this, as a fraction either way, counts as steep.
    public static let steepGrade = 0.04
    /// The time on steep climbs, and on steep descents, a scale needs: 30 minutes.
    public static let minimumSteepSeconds: TimeInterval = 1_800
    /// The fewest runs a fit is made from.
    public static let minimumRuns = 4
    /// How much lower, as a fraction, the held-back error must be for the personal curve to count as better.
    public static let requiredImprovement = 0.03
    /// The first seconds of a run that aren't scored, while the heart rate rises from rest.
    public static let warmUpSeconds: TimeInterval = 180
    /// Every this many runs, in time order, is held back from the fit.
    public static let holdOutEvery = 4
    static let timeConstantRange: ClosedRange<Double> = 5...150
    static let slopeRange: ClosedRange<Double> = 1...120
    static let driftRange: ClosedRange<Double> = -20...40

    /// Creates a fitter.
    public init() {}

    /// The fit over `runs`, or `nil` with fewer than ``minimumRuns`` usable runs (those of more than 20 steps).
    ///
    /// - Parameter runs: The runs, oldest first, so that the held-back ones are spread over the whole period.
    ///
    /// Every ``holdOutEvery``th run is held back: the standard and the personal curves are each fitted
    /// (lag, effort slope and drift as well) on the rest and judged on those. The scales returned are then fitted on
    /// all the runs.
    public func fit(runs: [Run]) -> Fit? {
        let usable = runs.filter { $0.steps.count > 20 }
        guard usable.count >= Self.minimumRuns else { return nil }
        let uphillSeconds = usable.reduce(0) { $0 + $1.steepUphillSeconds }
        let downhillSeconds = usable.reduce(0) { $0 + $1.steepDownhillSeconds }
        let fitUp = uphillSeconds >= Self.minimumSteepSeconds
        let fitDown = downhillSeconds >= Self.minimumSteepSeconds
        let held = usable.indices.filter { $0 % Self.holdOutEvery == Self.holdOutEvery - 1 }.map { usable[$0] }
        let training = usable.indices.filter { $0 % Self.holdOutEvery != Self.holdOutEvery - 1 }.map { usable[$0] }

        let standardOnTraining = optimise(runs: training, fitUp: false, fitDown: false)
        let personalOnTraining = optimise(runs: training, fitUp: fitUp, fitDown: fitDown)
        let standardError = rootMeanSquare(runs: held, parameters: standardOnTraining)
        let personalError = rootMeanSquare(runs: held, parameters: personalOnTraining)
        // Held-back runs with nothing past the warm-up say nothing about either curve.
        guard standardError.isFinite, personalError.isFinite else { return nil }
        let final = optimise(runs: usable, fitUp: fitUp, fitDown: fitDown)
        return Fit(
            uphillScale: final.uphill, downhillScale: final.downhill, riseSeconds: final.rise, fallSeconds: final.fall,
            standardError: standardError, personalError: personalError, uphillSeconds: uphillSeconds,
            downhillSeconds: downhillSeconds, runCount: usable.count)
    }

    // MARK: The model

    struct Parameters {
        var uphill = 1.0
        var downhill = 1.0
        var rise = 40.0
        var fall = 60.0
        var slope = 25.0
        var drift = 5.0

        var vector: [Double] {
            get { [uphill, downhill, rise, fall, slope, drift] }
            set { (uphill, downhill, rise, fall, slope, drift) = (newValue[0], newValue[1], newValue[2], newValue[3], newValue[4], newValue[5]) }
        }

        func clamped() -> Parameters {
            var copy = self
            copy.uphill = min(max(uphill, PersonalGradeCostModel.scaleRange.lowerBound), PersonalGradeCostModel.scaleRange.upperBound)
            copy.downhill = min(max(downhill, PersonalGradeCostModel.scaleRange.lowerBound), PersonalGradeCostModel.scaleRange.upperBound)
            copy.rise = min(max(rise, GradeCostFitter.timeConstantRange.lowerBound), GradeCostFitter.timeConstantRange.upperBound)
            copy.fall = min(max(fall, GradeCostFitter.timeConstantRange.lowerBound), GradeCostFitter.timeConstantRange.upperBound)
            copy.slope = min(max(slope, GradeCostFitter.slopeRange.lowerBound), GradeCostFitter.slopeRange.upperBound)
            copy.drift = min(max(drift, GradeCostFitter.driftRange.lowerBound), GradeCostFitter.driftRange.upperBound)
            return copy
        }
    }

    /// The squared error and the number of scored steps of `run`, with the run's own offset taken out: the offset that
    /// makes the mean error zero, since the day's heat, fatigue and caffeine move the whole run's heart rate.
    private func errors(of run: Run, parameters: Parameters) -> (sumSquares: Double, count: Int) {
        let model = PersonalGradeCostModel(uphillScale: parameters.uphill, downhillScale: parameters.downhill)
        var latent = 0.0
        var residuals: [Double] = []
        residuals.reserveCapacity(run.steps.count)
        var previous: TimeInterval = 0
        for (index, step) in run.steps.enumerated() {
            let effort = step.speed * model.costFactor(atGrade: step.grade)
            let target = parameters.slope * effort + parameters.drift * step.elapsed / 3_600
            if index == 0 { latent = target }
            let seconds = max(step.elapsed - previous, step.duration)
            let tau = target >= latent ? parameters.rise : parameters.fall
            latent += (target - latent) * (1 - exp(-seconds / tau))
            previous = step.elapsed
            if step.elapsed >= Self.warmUpSeconds { residuals.append(step.heartRate - latent) }
        }
        guard !residuals.isEmpty else { return (0, 0) }
        let mean = residuals.reduce(0, +) / Double(residuals.count)
        return (residuals.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }, residuals.count)
    }

    private func loss(runs: [Run], parameters: Parameters) -> Double {
        runs.reduce(0) { $0 + errors(of: $1, parameters: parameters).sumSquares }
    }

    private func rootMeanSquare(runs: [Run], parameters: Parameters) -> Double {
        let totals = runs.map { errors(of: $0, parameters: parameters) }
        let count = totals.reduce(0) { $0 + $1.count }
        guard count > 0 else { return .infinity }
        return (totals.reduce(0) { $0 + $1.sumSquares } / Double(count)).squareRoot()
    }

    // MARK: The search

    /// The parameters that fit `runs` best, by a Nelder-Mead search from two starting points; a scale that isn't
    /// `fitUp` or `fitDown` stays 1.
    private func optimise(runs: [Run], fitUp: Bool, fitDown: Bool) -> Parameters {
        guard !runs.isEmpty else { return Parameters() }
        var free = [2, 3, 4, 5]
        if fitUp { free.append(0) }
        if fitDown { free.append(1) }
        let steps = [0.1, 0.1, 15.0, 20.0, 8.0, 5.0]
        func evaluate(_ vector: [Double]) -> Double {
            var parameters = Parameters()
            parameters.vector = vector
            return loss(runs: runs, parameters: parameters.clamped())
        }
        var best: (loss: Double, vector: [Double])?
        for start in [Parameters(), Parameters(uphill: 1, downhill: 1, rise: 20, fall: 90, slope: 40, drift: 0)] {
            let result = Self.nelderMead(start: start.vector, free: free, steps: steps, evaluate: evaluate)
            if best == nil || result.loss < best!.loss { best = result }
        }
        var parameters = Parameters()
        parameters.vector = best?.vector ?? parameters.vector
        return parameters.clamped()
    }

    /// Minimises `evaluate` over the `free` coordinates of `start` by Nelder-Mead; the others keep their value.
    private static func nelderMead(
        start: [Double], free: [Int], steps: [Double], evaluate: ([Double]) -> Double
    ) -> (loss: Double, vector: [Double]) {
        var simplex: [[Double]] = [start]
        for index in free {
            var point = start
            point[index] += steps[index]
            simplex.append(point)
        }
        var values = simplex.map(evaluate)
        for _ in 0..<120 {
            let order = values.indices.sorted { values[$0] < values[$1] }
            simplex = order.map { simplex[$0] }
            values = order.map { values[$0] }
            if values[values.count - 1] - values[0] < 1e-6 * max(values[0], 1) { break }
            var centroid = [Double](repeating: 0, count: start.count)
            for point in simplex.dropLast() { for index in free { centroid[index] += point[index] / Double(simplex.count - 1) } }
            func along(_ factor: Double) -> [Double] {
                var point = centroid
                for index in free { point[index] = centroid[index] + factor * (simplex[simplex.count - 1][index] - centroid[index]) }
                return point
            }
            let reflected = along(-1)
            let reflectedValue = evaluate(reflected)
            if reflectedValue < values[0] {
                let expanded = along(-2)
                let expandedValue = evaluate(expanded)
                if expandedValue < reflectedValue { simplex[simplex.count - 1] = expanded; values[values.count - 1] = expandedValue }
                else { simplex[simplex.count - 1] = reflected; values[values.count - 1] = reflectedValue }
            } else if reflectedValue < values[values.count - 2] {
                simplex[simplex.count - 1] = reflected
                values[values.count - 1] = reflectedValue
            } else {
                let contracted = along(reflectedValue < values[values.count - 1] ? -0.5 : 0.5)
                let contractedValue = evaluate(contracted)
                if contractedValue < min(reflectedValue, values[values.count - 1]) {
                    simplex[simplex.count - 1] = contracted
                    values[values.count - 1] = contractedValue
                } else {
                    for index in 1..<simplex.count {
                        for coordinate in free { simplex[index][coordinate] = simplex[0][coordinate] + 0.5 * (simplex[index][coordinate] - simplex[0][coordinate]) }
                        values[index] = evaluate(simplex[index])
                    }
                }
            }
        }
        let bestIndex = values.indices.min { values[$0] < values[$1] } ?? 0
        return (values[bestIndex], simplex[bestIndex])
    }
}
