import Foundation
import TrainingCore

/// `explain_metric`: how a figure is defined and worked out, with the constants the code uses, so a model quotes them instead of guessing.
public struct ExplainMetricTool: TrainingTool {
    /// Which metric.
    public struct Input: ToolInput {
        /// One of the names in `ExplainMetricTool.metrics`, for example `ctl` or `tsb`.
        public var metric: String

        public init(metric: String) { self.metric = metric }

        public static let example = Input(metric: "tsb")
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        public var metric: String
        public var unit: String
        public var definition: String
        /// The tool that returns it.
        public var tools: [String]
        /// The other names this tool knows.
        public var available: [String]
    }

    /// The known metrics: name, unit, definition and the tools that return them.
    static let metrics: [String: (unit: String, definition: String, tools: [String])] = [
        "trimp": ("TRIMP", "Training impulse: the load of one activity from its heart rate (exponential weighting by intensity), or duration times perceived exertion when there is no heart rate, or a manual or planned estimate. `load_method` says which.", ["list_activities", "get_activity"]),
        "ctl": ("TRIMP/day", "Chronic training load (fitness): an exponentially weighted average of daily TRIMP with a 42-day time constant.", ["get_fitness_metrics", "get_load_status"]),
        "atl": ("TRIMP/day", "Acute training load (fatigue): the same average with a 7-day time constant.", ["get_fitness_metrics", "get_load_status"]),
        "tsb": ("TRIMP/day", "Training stress balance (form): the previous day's CTL minus its ATL, so the form at the start of the day. Negative is tired, positive is fresh.", ["get_fitness_metrics", "get_load_status"]),
        "ramp": ("CTL/week", "How fast fitness rises: (CTL on the day minus CTL N days earlier) over N days, times 7. Reported over 7 and 28 days.", ["get_load_status"]),
        "acute_chronic_ratio": ("ratio", "ATL divided by CTL. Above about 1.3 means a recent load far above what fitness is built for.", ["get_load_status"]),
        "monotony": ("ratio", "Mean daily load over its standard deviation across the last 7 days. High when every day is similar. Undefined in a week of rest.", ["get_fitness_metrics", "get_load_status"]),
        "strain": ("TRIMP", "The last 7 days' load times monotony.", ["get_fitness_metrics", "get_load_status"]),
        "easy_share": ("fraction", "Heart-rate time in zones 1 and 2 over all heart-rate time.", ["get_period_stats", "compare_periods"]),
        "power_decoupling": ("percent", "Drop in power per heartbeat from the first to the second half of an activity of an hour or more, after a 10-minute warm-up. Under about 5 percent suggests a good aerobic base.", ["get_activity"]),
    ]

    public static let name = "explain_metric"
    public static let description = """
        How a training metric is defined and worked out (TRIMP, CTL, ATL, TSB, ramp, acute_chronic_ratio, monotony, strain, \
        easy_share, power_decoupling), with its unit and the tool that returns it. Use it to quote the real definition.
        """
    public static let isMutating = false

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let key = input.metric.lowercased().replacingOccurrences(of: " ", with: "_")
        guard let found = Self.metrics[key] else { throw UnknownMetric(text: input.metric, known: Self.metrics.keys.sorted()) }
        return Output(
            metric: key, unit: found.unit, definition: found.definition, tools: found.tools, available: Self.metrics.keys.sorted())
    }

    /// The tool-facing error for a metric we do not define.
    struct UnknownMetric: Error, LocalizedError, Equatable {
        let text: String
        let known: [String]
        var errorDescription: String? { "'\(text)' is not a metric I define. Use one of: \(known.joined(separator: ", "))." }
    }
}
