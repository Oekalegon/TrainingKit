import Foundation

/// Averages readings over consecutive windows, one value per window that has any, so a pause stays a gap.
enum WindowAverage {
    static func average(
        _ readings: [(time: Date, value: Double)], everySeconds seconds: TimeInterval
    ) -> [(time: Date, value: Double)] {
        let sorted = readings.sorted { $0.time < $1.time }
        guard seconds > 0, let origin = sorted.first?.time else { return sorted }
        var result: [(time: Date, value: Double)] = []
        var window = 0
        var times = 0.0
        var values = 0.0
        var members = 0

        func flush() {
            guard members > 0 else { return }
            result.append((origin.addingTimeInterval(times / Double(members)), values / Double(members)))
            (times, values, members) = (0, 0, 0)
        }
        for reading in sorted {
            let index = Int(reading.time.timeIntervalSince(origin) / seconds)
            if index != window {
                flush()
                window = index
            }
            times += reading.time.timeIntervalSince(origin)
            values += reading.value
            members += 1
        }
        flush()
        return result
    }
}
