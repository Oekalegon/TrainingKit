import Foundation
import Testing
@testable import TrainingCore

private let today = Date(timeIntervalSince1970: 1_700_000_000)
private let day: TimeInterval = 86_400

private func athlete(lthr: Double? = 170, thresholdPace: Double = 300) -> AthleteProfile {
    AthleteProfile(
        sex: .male, paceModel: PaceModel(thresholdPaceSecondsPerKilometer: thresholdPace),
        timeZone: TimeZone(identifier: "UTC")!,
        heartRateZoneHistory: [
            HeartRateZoneSettings(
                effectiveDate: .distantPast, restingHeartRateBPM: 50, maxHeartRateBPM: 190,
                lactateThresholdHeartRateBPM: lthr)
        ])
}

private func activity(
    _ sport: Sport = .running, daysAgo: Double, source: PowerSource? = .appleWatch, efforts: PowerEfforts?
) -> Activity {
    var activity = Activity(
        source: .healthKit(UUID()), sport: sport, start: today.addingTimeInterval(-daysAgo * day), duration: 3_600)
    activity.powerSource = source
    activity.powerEfforts = efforts
    return activity
}

/// A stretch on the line watts = 3 × bpm − 230 (280 W at a threshold heart rate of 170), 4 m/s per 250 W.
private func stretch(bpm: Double, grade: Double? = 0, speedPerWatt: Double = 0.016) -> SteadyStretch {
    let watts = 3 * bpm - 230
    return SteadyStretch(
        startOffset: 700, duration: 600, meanWatts: watts, meanHeartRate: bpm, meanSpeed: watts * speedPerWatt,
        meanGrade: grade)
}

private func efforts(_ stretches: [SteadyStretch] = [], best: [BestMeanPower] = []) -> PowerEfforts {
    PowerEfforts(bestMeanPowers: best, steadyStretches: stretches)
}

/// The best mean powers of a critical power of 250 W and a W′ of 20 kJ.
private func criticalEfforts(endHeartRate: Double?) -> PowerEfforts {
    efforts(best: [180, 300, 600, 1_200].map {
        BestMeanPower(durationSeconds: $0, watts: 250 + 20_000 / $0, startOffset: 0, endHeartRate: endHeartRate)
    })
}

@Suite("Power threshold estimator (IOS-186)")
struct PowerThresholdEstimatorTests {
    private let estimator = PowerThresholdEstimator()

    private func run(
        _ activities: [Activity], athlete: AthleteProfile = athlete(), sport: Sport = .running,
        source: PowerSource = .appleWatch
    ) -> PowerThresholdEstimation {
        estimator.estimate(activities: activities, athlete: athlete, sport: sport, source: source, asOf: today)
    }

    @Test("power at threshold heart rate is read off the line through the steady stretches")
    func heartRateLine() throws {
        let runs = [
            activity(daysAgo: 3, efforts: efforts([stretch(bpm: 130), stretch(bpm: 140), stretch(bpm: 150)])),
            activity(daysAgo: 10, efforts: efforts([stretch(bpm: 135), stretch(bpm: 160), stretch(bpm: 165)])),
        ]
        let estimate = try #require(run(runs).heartRate)
        #expect(abs(estimate.watts - 280) < 0.001)
        #expect(estimate.confidence == .good)
        #expect(estimate.inputCount == 6)
        #expect(estimate.activityCount == 2)
        #expect(estimate.heartRateRange == 130...165)
    }

    @Test("a line that stops well short of the threshold heart rate is uncertain")
    func stretched() throws {
        let runs = [activity(daysAgo: 3, efforts: efforts([130, 135, 140, 145, 150].map { stretch(bpm: $0) }))]
        #expect(try #require(run(runs).heartRate).confidence == .uncertain)
    }

    @Test("too few stretches, too narrow a spread or no threshold heart rate give no heart-rate estimate")
    func notEnough() {
        let few = [activity(daysAgo: 3, efforts: efforts([130, 150, 160].map { stretch(bpm: $0) }))]
        #expect(run(few).heartRate == nil)
        let narrow = [activity(daysAgo: 3, efforts: efforts([150, 151, 152, 153, 154].map { stretch(bpm: $0) }))]
        #expect(run(narrow).heartRate == nil)
        let enough = [activity(daysAgo: 3, efforts: efforts([130, 140, 150, 160, 165].map { stretch(bpm: $0) }))]
        #expect(run(enough, athlete: athlete(lthr: nil)).heartRate == nil)
    }

    @Test("only the last six weeks, the same sport and the same power source count")
    func filters() {
        let stretches = efforts([130, 140, 150, 160, 165].map { stretch(bpm: $0) })
        #expect(run([activity(daysAgo: 50, efforts: stretches)]).heartRate == nil)
        #expect(run([activity(.cycling, daysAgo: 3, efforts: stretches)]).heartRate == nil)
        #expect(run([activity(daysAgo: 3, source: .stryd, efforts: stretches)]).heartRate == nil)
        // A run whose source isn't read yet counts as the Watch's, a ride's as a power meter's.
        #expect(run([activity(daysAgo: 3, source: nil, efforts: stretches)]).heartRate != nil)
        #expect(run([activity(.cycling, daysAgo: 3, source: nil, efforts: stretches)], sport: .cycling, source: .powerMeter).heartRate != nil)
    }

    @Test("a runner's hilly stretches are left out, a rider's are not")
    func grade() {
        let hilly = efforts([130, 140, 150, 160, 165].map { stretch(bpm: $0, grade: 0.06) })
        #expect(run([activity(daysAgo: 3, efforts: hilly)]).heartRate == nil)
        #expect(run([activity(.cycling, daysAgo: 3, source: .powerMeter, efforts: hilly)], sport: .cycling, source: .powerMeter).heartRate != nil)
    }

    @Test("power per speed times the threshold speed, for running only")
    func powerPerSpeed() throws {
        // 62.5 W per m/s; a 300 s/km threshold pace is 3.333 m/s.
        let runs = [activity(daysAgo: 3, efforts: efforts([stretch(bpm: 130), stretch(bpm: 140), stretch(bpm: 150)]))]
        let estimate = try #require(run(runs).powerPerSpeed)
        #expect(abs(estimate.watts - 62.5 * 1_000 / 300) < 0.001)
        let ride = [activity(.cycling, daysAgo: 3, source: .powerMeter, efforts: efforts([130, 140, 150].map { stretch(bpm: $0) }))]
        #expect(run(ride, sport: .cycling, source: .powerMeter).powerPerSpeed == nil)
    }

    @Test("the aerobic line is the heart-rate line read at the top of heart-rate zone 2, and economy is the median watts per speed (IOS-188)")
    func progressLines() throws {
        let runs = [activity(daysAgo: 3, efforts: efforts([130, 140, 150, 160, 165].map { stretch(bpm: $0) }))]
        let result = run(runs)
        let top = try #require(athlete().heartRateZoneModel(asOf: today)?.zoneBPMRange(2)?.upperBound)
        #expect(abs(try #require(result.aerobicWatts) - (3 * top - 230)) < 0.001)
        #expect(abs(try #require(result.wattsPerMeterPerSecond) - 62.5) < 0.001)
        // Cycling has no watts per speed, and no stretches no lines.
        #expect(run([], sport: .running).aerobicWatts == nil && run([]).wattsPerMeterPerSecond == nil)
        let ride = [activity(.cycling, daysAgo: 3, source: .powerMeter, efforts: efforts([130, 140, 150, 160, 165].map { stretch(bpm: $0) }))]
        #expect(run(ride, sport: .cycling, source: .powerMeter).wattsPerMeterPerSecond == nil)
    }

    @Test("the aerobic speed is the speed-against-heart-rate line read at the top of zone 2, for running only (IOS-189)")
    func aerobicSpeed() throws {
        let beats: [Double] = [130, 140, 150, 160, 165]
        let top = try #require(athlete().heartRateZoneModel(asOf: today)?.zoneBPMRange(2)?.upperBound)
        let slow = run([activity(daysAgo: 3, efforts: efforts(beats.map { stretch(bpm: $0) }))])
        #expect(abs(try #require(slow.aerobicSpeed) - (3 * top - 230) * 0.016) < 0.001)
        // Faster at the same heart rates: a higher aerobic speed, with the same power-against-heart-rate line.
        let fast = run([activity(daysAgo: 3, efforts: efforts(beats.map { stretch(bpm: $0, speedPerWatt: 0.017) }))])
        #expect(try #require(fast.aerobicSpeed) > (try #require(slow.aerobicSpeed)))
        #expect(abs(try #require(fast.aerobicWatts) - (try #require(slow.aerobicWatts))) < 0.001)
        // Stretches without a speed, hilly ones, a ride and no stretches give none.
        let noSpeed = beats.map { SteadyStretch(startOffset: 700, duration: 600, meanWatts: 3 * $0 - 230, meanHeartRate: $0, meanSpeed: nil, meanGrade: 0) }
        #expect(run([activity(daysAgo: 3, efforts: efforts(noSpeed))]).aerobicSpeed == nil)
        #expect(run([activity(daysAgo: 3, efforts: efforts(beats.map { stretch(bpm: $0, grade: 0.06) }))]).aerobicSpeed == nil)
        let ride = [activity(.cycling, daysAgo: 3, source: .powerMeter, efforts: efforts(beats.map { stretch(bpm: $0) }))]
        #expect(run(ride, sport: .cycling, source: .powerMeter).aerobicSpeed == nil)
        #expect(run([]).aerobicSpeed == nil)
    }

    @Test("critical power is fitted to maximal efforts and wins")
    func criticalPower() throws {
        let runs = [
            activity(daysAgo: 5, efforts: criticalEfforts(endHeartRate: 172)),
            activity(daysAgo: 8, efforts: efforts([130, 140, 150, 160, 165].map { stretch(bpm: $0) })),
        ]
        let result = run(runs)
        let critical = try #require(result.criticalPower)
        #expect(abs(critical.watts - 250) < 0.001)
        #expect(critical.confidence == .good)
        #expect(result.chosen?.method == .criticalPower)
    }

    @Test("efforts that weren't maximal give only a lower bound, and the heart-rate estimate counts instead")
    func lowerBound() throws {
        let runs = [
            activity(daysAgo: 5, efforts: criticalEfforts(endHeartRate: 150)),
            activity(daysAgo: 8, efforts: efforts([130, 140, 150, 160, 165].map { stretch(bpm: $0) })),
        ]
        let result = run(runs)
        let critical = try #require(result.criticalPower)
        #expect(critical.confidence == .lowerBound)
        #expect(abs(critical.watts - (250 + 20_000 / 1_200)) < 0.001)
        #expect(result.chosen?.method == .heartRate)
    }

    @Test("efforts older than 30 days count for a little less, and none older than 90 days")
    func criticalPowerAge() throws {
        let old = run([activity(daysAgo: 60, efforts: criticalEfforts(endHeartRate: 172))])
        let fresh = run([activity(daysAgo: 5, efforts: criticalEfforts(endHeartRate: 172))])
        let scaled = try #require(old.criticalPower).watts
        #expect(scaled < (try #require(fresh.criticalPower).watts))
        #expect(scaled > 0.95 * 250)
        #expect(run([activity(daysAgo: 100, efforts: criticalEfforts(endHeartRate: 172))]).criticalPower == nil)
    }

    @Test("maximal efforts of under ten minutes alone give no critical power fit")
    func shortEffortsOnly() {
        let short = efforts(best: [180, 300].map {
            BestMeanPower(durationSeconds: $0, watts: 250 + 20_000 / $0, startOffset: 0, endHeartRate: 175)
        })
        #expect(run([activity(daysAgo: 5, efforts: short)]).criticalPower == nil)
    }

    @Test("a running estimate more than 8 % from the chosen one is flagged")
    func disagreement() throws {
        let runs = [activity(daysAgo: 3, efforts: efforts([130, 140, 150, 160, 165].map { stretch(bpm: $0) }))]
        // 280 W by heart rate; 62.5 W per m/s × 3.333 = 208 W by pace.
        #expect(run(runs).disagree)
        // A 225 s/km threshold pace (4.44 m/s) makes it 278 W, within 8 %.
        #expect(!run(runs, athlete: athlete(thresholdPace: 225)).disagree)
    }

    @Test("with nothing to go on there is no estimate")
    func nothing() {
        let result = run([])
        #expect(result.chosen == nil && result.heartRate == nil && result.criticalPower == nil && !result.disagree)
    }
}
