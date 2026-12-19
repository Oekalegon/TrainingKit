import Foundation
import Testing
@testable import TrainingCore

private let today = Date(timeIntervalSince1970: 1_700_000_000)
private let day: TimeInterval = 86_400

private func profile(_ history: [PowerThresholdSettings] = []) -> AthleteProfile {
    AthleteProfile(
        sex: .male, paceModel: PaceModel(thresholdPaceSecondsPerKilometer: 300), timeZone: TimeZone(identifier: "UTC")!,
        heartRateZoneHistory: [
            HeartRateZoneSettings(
                effectiveDate: .distantPast, restingHeartRateBPM: 50, maxHeartRateBPM: 190,
                lactateThresholdHeartRateBPM: 170)
        ],
        powerThresholdHistory: history)
}

/// A run `daysAgo` with stretches on the line watts = `slope` × bpm − `offset`: 280 W at 170 bpm for 3, 230.
private func run(daysAgo: Double, offset: Double = 230) -> Activity {
    var activity = Activity(
        source: .healthKit(UUID()), sport: .running, start: today.addingTimeInterval(-daysAgo * day), duration: 3_600)
    activity.powerSource = .appleWatch
    activity.powerEfforts = PowerEfforts(
        bestMeanPowers: [],
        steadyStretches: [130, 140, 150, 160, 165].map {
            SteadyStretch(
                startOffset: 700, duration: 600, meanWatts: 3 * $0 - offset, meanHeartRate: $0, meanSpeed: nil,
                meanGrade: 0)
        })
    return activity
}

private func threshold(_ watts: Double, daysAgo: Double, source: ThresholdPowerSource = .estimate) -> PowerThresholdSettings {
    PowerThresholdSettings(
        effectiveDate: today.addingTimeInterval(-daysAgo * day), sport: .running, powerSource: .appleWatch,
        thresholdWatts: watts, source: source)
}

@Suite("Weekly power threshold series (IOS-187)")
struct PowerThresholdSeriesTests {
    private let estimator = PowerThresholdEstimator()
    private let runs = [run(daysAgo: 1), run(daysAgo: 8)]

    private func updated(_ history: [PowerThresholdSettings], activities: [Activity]? = nil) -> [PowerThresholdSettings] {
        profile(history).updatingEstimatedPowerThreshold(
            activities: activities ?? runs, sport: .running, source: .appleWatch, asOf: today
        ).powerThresholdHistory
    }

    @Test("the series has a point a week, oldest first, the last on the day")
    func series() {
        let points = estimator.weeklySeries(
            activities: runs, athlete: profile(), sport: .running, source: .appleWatch, through: today, weeks: 4)
        #expect(points.count == 4)
        #expect(points.last?.date == today)
        #expect(points[0].date == today.addingTimeInterval(-21 * day))
        #expect(points[0].estimation.chosen == nil)
        #expect(abs((points[3].estimation.chosen?.watts ?? 0) - 280) < 0.001)
    }

    @Test("with no threshold yet, steady estimates write the first one")
    func first() throws {
        let history = updated([])
        let entry = try #require(history.first)
        #expect(history.count == 1 && entry.source == .estimate && entry.effectiveDate == today)
        #expect(abs(entry.thresholdWatts - 280) < 0.001)
    }

    @Test("an estimate more than 3 % from the threshold in effect, two weeks running, replaces it")
    func moved() throws {
        let history = updated([threshold(250, daysAgo: 60)])
        #expect(history.count == 2)
        #expect(abs(try #require(history.last).thresholdWatts - 280) < 0.001)
    }

    @Test("a change of 3 % or less leaves it")
    func small() {
        #expect(updated([threshold(274, daysAgo: 60)]).count == 1)
    }

    @Test("a change that shows in only one of the two weeks leaves it")
    func oneWeek() {
        // A week ago the run of yesterday did not exist yet, so only today has a good estimate.
        let activities = [run(daysAgo: 1)]
        #expect(updated([threshold(250, daysAgo: 60)], activities: activities).count == 1)
    }

    @Test("a fresh test is not replaced, an old one is; a typed-in figure is")
    func protection() {
        #expect(updated([threshold(250, daysAgo: 60, source: .test(measuredOn: today.addingTimeInterval(-60 * day)))]).count == 1)
        #expect(updated([threshold(250, daysAgo: 200, source: .test(measuredOn: today.addingTimeInterval(-200 * day)))]).count == 2)
        #expect(updated([threshold(250, daysAgo: 60, source: .manual)]).count == 2)
    }

    @Test("a threshold from the last two weeks is left alone")
    func quiet() {
        #expect(updated([threshold(250, daysAgo: 5, source: .manual)]).count == 1)
    }

    @Test("without a good estimate nothing is written")
    func noEstimate() {
        #expect(updated([], activities: []).isEmpty)
    }

    @Test("another sport or source keeps its own history")
    func perSourceAndSport() {
        let other = PowerThresholdSettings(
            effectiveDate: today.addingTimeInterval(-60 * day), sport: .running, powerSource: .stryd,
            thresholdWatts: 250, source: .test(measuredOn: today.addingTimeInterval(-60 * day)))
        #expect(updated([other]).count == 2)
    }
}

/// A run with real samples, so the store works its efforts out: a 10 minute warm-up, then five 5 minute levels, none reaching the threshold heart rate of 170 so none counts as maximal, on the
/// line watts = 3 × bpm − 230.
private func sampledRun(daysAgo: Double) -> Activity {
    let start = today.addingTimeInterval(-daysAgo * day)
    var activity = Activity(source: .healthKit(UUID()), sport: .running, start: start, duration: 2_100)
    activity.powerSource = .appleWatch
    var levels: [(seconds: Int, bpm: Double)] = [(600, 100)]
    levels += [110, 125, 140, 155, 168].map { (300, Double($0)) }
    var offset = 0
    var power: [PowerSample] = []
    var heartRate: [HeartRateSample] = []
    for level in levels {
        for second in 0..<level.seconds {
            heartRate.append(HeartRateSample(time: start.addingTimeInterval(Double(offset + second)), bpm: level.bpm))
            if second % 5 == 0 {
                power.append(PowerSample(time: start.addingTimeInterval(Double(offset + second)), watts: 3 * level.bpm - 230))
            }
        }
        offset += level.seconds
    }
    activity.heartRate = heartRate
    activity.powerSamples = power
    return activity
}

@Suite("TrainingModel power threshold update (IOS-187)")
@MainActor
struct TrainingModelPowerThresholdTests {
    private func makeModel() -> (InMemoryStore, TrainingModel) {
        let store = InMemoryStore()
        let stores = StoreSet(
            activityStore: store, planStore: store, workoutStore: store,
            cycleStore: store, raceStore: store, athleteStore: store)
        return (store, TrainingModel(stores: stores, athlete: profile()))
    }

    @Test("the model writes the due threshold from stored activities and saves the profile")
    func writes() async throws {
        let (store, model) = makeModel()
        try await store.upsert([sampledRun(daysAgo: 1), sampledRun(daysAgo: 8)])
        #expect(try await model.updateEstimatedPowerThresholds(asOf: today))
        let entry = try #require(model.athlete.powerThresholdHistory.first)
        #expect(entry.sport == .running && entry.powerSource == .appleWatch && entry.source == .estimate)
        #expect(abs(entry.thresholdWatts - 280) < 20)
        #expect(try await model.updateEstimatedPowerThresholds(asOf: today) == false)
    }

    @Test("without activities nothing is written")
    func nothing() async throws {
        let (_, model) = makeModel()
        #expect(try await model.updateEstimatedPowerThresholds(asOf: today) == false)
    }

    @Test("the progress is a weekly point per week, with the estimates of that day")
    func progress() async throws {
        let (store, model) = makeModel()
        try await store.upsert([sampledRun(daysAgo: 1), sampledRun(daysAgo: 8)])
        let points = try await model.powerProgress(sport: .running, source: .appleWatch, weeks: 4, asOf: today)
        #expect(points.count == 4 && points.last?.date == today)
        #expect(points[0].estimation.chosen == nil)
        #expect(points[3].estimation.chosen != nil && points[3].estimation.aerobicWatts != nil)
    }
}
