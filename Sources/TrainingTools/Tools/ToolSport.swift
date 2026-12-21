import Foundation
import TrainingCore

/// How a ``Sport`` is named in tool results.
enum ToolSport {
    static func name(_ sport: Sport) -> String {
        switch sport {
        case .running: "running"
        case .cycling: "cycling"
        case .swimming: "swimming"
        case .strength: "strength"
        case .coreStrengthTraining: "core_strength"
        case .walking: "walking"
        case .rowing: "rowing"
        case .hiking: "hiking"
        case .other(let name): name
        }
    }

    /// The sport a model's text names, or `nil` when it names none we know.
    static func sport(named text: String) -> Sport? {
        switch text.lowercased() {
        case "running", "run": .running
        case "cycling", "bike", "ride": .cycling
        case "swimming", "swim": .swimming
        case "strength": .strength
        case "core_strength": .coreStrengthTraining
        case "walking", "walk": .walking
        case "rowing": .rowing
        case "hiking", "hike": .hiking
        default: nil
        }
    }
}

/// Stable names for kit enums in tool results, so a renamed Swift case never changes what a model sees.
enum ToolNames {
    static func zoneMethod(_ method: HeartRateZoneMethod) -> String {
        switch method {
        case .percentageOfMaxHeartRate: "percentage_of_max_heart_rate"
        case .karvonen: "heart_rate_reserve"
        case .lactateThreshold: "lactate_threshold"
        }
    }

    static func loadMethod(_ method: LoadMethod) -> String {
        switch method {
        case .exponentialTRIMP: "trimp_from_heart_rate"
        case .durationRPE: "duration_times_perceived_exertion"
        case .estimatedFromPlan: "estimated_from_plan"
        case .manual: "entered_manually"
        }
    }

    /// A payload-free case name as `snake_case`, for enums whose cases carry no values (a test checks each one).
    static func snake(_ value: some Any) -> String {
        let characters = Array(String(describing: value))
        var result = ""
        for (index, character) in characters.enumerated() {
            if character.isUppercase, index > 0 {
                let previous = characters[index - 1]
                let next = index + 1 < characters.count ? characters[index + 1] : nil
                // A word starts after a lowercase letter or digit, and where an acronym ends and a word begins (HR|Test).
                if !previous.isUppercase || (next?.isLowercase ?? false) { result.append("_") }
            }
            result.append(contentsOf: character.lowercased())
        }
        return result
    }
}
