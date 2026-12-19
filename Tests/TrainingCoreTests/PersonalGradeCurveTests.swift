import Foundation
import Testing
@testable import TrainingCore

/// A small deterministic generator, so the made-up runs are the same every time.
private struct Lcg {
    var state: UInt64
    mutating func next() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(state >> 11) / Double(1 << 53)
    }
    /// A roughly normal number (sum of twelve uniforms), mean 0, deviation 1.
    mutating func normal() -> Double { (0..<12).reduce(0) { sum, _ in sum + next() } - 6 }
}

/// Runs whose heart rate follows the model of ``GradeCostFitter`` with the given truth, on rolling ground.
private func runs(
    count: Int = 12, uphill: Double, downhill: Double, rise: Double = 35, fall: Double = 70, slope: Double = 28,
    drift: Double = 6, grades: [Double] = [-0.08, -0.05, 0, 0.02, 0.06, 0.09, 0, -0.06, 0.07], noise: Double = 1.5, seed: UInt64 = 7
) -> [GradeCostFitter.Run] {
    var random = Lcg(state: seed)
    let truth = PersonalGradeCostModel(uphillScale: uphill, downhillScale: downhill)
    let standard = StandardGradeCostModel()
    return (0..<count).map { _ in
        let flatEffort = 2.8 + 0.4 * random.next()
        let offset = 100 + 10 * random.normal()
        var steps: [GradeCostFitter.Step] = []
        var latent = 0.0
        var elapsed = 0.0
        for index in 0..<600 {
            elapsed += 5
            // A segment of four minutes at one grade, in a different order each run.
            let grade = grades[(index / 48 + Int(offset)) % grades.count]
            // A runner slows on a climb by the standard curve, and surges a little now and then.
            let surge = 1 + 0.12 * sin(Double(index) / 9)
            let speed = flatEffort / standard.costFactor(atGrade: grade) * surge
            let target = slope * speed * truth.costFactor(atGrade: grade) + offset + drift * elapsed / 3_600
            if index == 0 { latent = target }
            let tau = target >= latent ? rise : fall
            latent += (target - latent) * (1 - exp(-5 / tau))
            steps.append(GradeCostFitter.Step(
                elapsed: elapsed, duration: 5, speed: speed, grade: grade, heartRate: latent + noise * random.normal()))
        }
        return GradeCostFitter.Run(steps: steps)
    }
}

@Suite("Personal grade-cost curve (IOS-189)")
struct PersonalGradeCurveTests {
    @Test("a scale of one is the standard curve; the scales stretch the distance from the flat cost and are held to 0.8–1.2")
    func model() {
        let standard = StandardGradeCostModel()
        #expect(PersonalGradeCostModel().costFactor(atGrade: 0.08) == standard.costFactor(atGrade: 0.08))
        let climb = standard.costFactor(atGrade: 0.08)
        let descent = standard.costFactor(atGrade: -0.09)
        let personal = PersonalGradeCostModel(uphillScale: 1.1, downhillScale: 0.9)
        #expect(abs(personal.costFactor(atGrade: 0.08) - (1 + (climb - 1) * 1.1)) < 1e-12)
        #expect(abs(personal.costFactor(atGrade: -0.09) - (1 + (descent - 1) * 0.9)) < 1e-12)
        #expect(personal.costFactor(atGrade: 0) == 1)
        #expect(PersonalGradeCostModel(uphillScale: 5, downhillScale: -1).uphillScale == 1.2)
        #expect(PersonalGradeCostModel(uphillScale: 5, downhillScale: -1).downhillScale == 0.8)
        #expect(PersonalGradeCostModel(uphillScale: .nan).uphillScale == 1)
    }

    @Test("a runner who pays more for climbs is found out, and the fitted curve predicts held-back runs better")
    func recoversUphill() throws {
        let fit = try #require(GradeCostFitter().fit(runs: runs(uphill: 1.15, downhill: 1)))
        #expect(abs(fit.uphillScale - 1.15) < 0.06, "uphill \(fit.uphillScale)")
        #expect(fit.isBetter, "standard \(fit.standardError), personal \(fit.personalError)")
        #expect(abs(fit.riseSeconds - 35) < 15 && abs(fit.fallSeconds - 70) < 30, "lag \(fit.riseSeconds), \(fit.fallSeconds)")
    }

    @Test("a runner who follows the standard curve gets no better fit from the personal one")
    func standardRunner() throws {
        let fit = try #require(GradeCostFitter().fit(runs: runs(uphill: 1, downhill: 1)))
        #expect(!fit.isBetter, "standard \(fit.standardError), personal \(fit.personalError)")
        #expect(abs(fit.uphillScale - 1) < 0.06, "uphill \(fit.uphillScale)")
    }

    @Test("without time on steep ground a scale stays one")
    func noSteepGround() throws {
        let fit = try #require(GradeCostFitter().fit(runs: runs(uphill: 1.15, downhill: 0.9, grades: [0, 0.01, -0.01, 0.02, 0])))
        #expect(fit.uphillScale == 1 && fit.downhillScale == 1)
        #expect(!fit.isBetter)
    }

    @Test("too few runs give no fit")
    func tooFew() {
        #expect(GradeCostFitter().fit(runs: runs(count: 3, uphill: 1.1, downhill: 1)) == nil)
    }
}
