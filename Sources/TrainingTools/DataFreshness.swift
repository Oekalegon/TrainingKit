import Foundation
import TrainingCore

/// How current the data a tool read is (KIT-25), so a model can warn instead of treating a stale week as the whole story.
///
/// A server sends it as `dataAsOf` with every result. The dates are ISO 8601 text in the athlete's time zone.
public struct DataFreshness: Codable, Sendable, Equatable {
    /// When the newest completed activity started; `nil` when there is none or it couldn't be read.
    public var latestActivityStart: String?
    /// When the device holding the data last heard from the device that records workouts; `nil` when the host doesn't know.
    public var lastPhoneLink: String?

    public init(latestActivityStart: String? = nil, lastPhoneLink: String? = nil) {
        self.latestActivityStart = latestActivityStart
        self.lastPhoneLink = lastPhoneLink
    }
}

extension ToolContext {
    /// The freshness of what this context reads. A failed read of the activities leaves the date out, so that it never
    /// fails the tool call it travels with.
    public func dataFreshness() async -> DataFreshness {
        let latest = try? await stores.activityStore.activityListItems(in: Date.distantPast...Date.distantFuture).map(\.start).max()
        let style = Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: athlete.timeZone)
        return DataFreshness(
            latestActivityStart: (latest ?? nil)?.formatted(style), lastPhoneLink: lastPhoneLink?.formatted(style))
    }
}
