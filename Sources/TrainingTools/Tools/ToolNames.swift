import Foundation
import TrainingCore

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
                // A capital that ends the name after a digit is a unit and stays with it (3K).
                let isUnit = previous.isNumber && next == nil
                if !isUnit, !previous.isUppercase || (next?.isLowercase ?? false) { result.append("_") }
            }
            result.append(contentsOf: character.lowercased())
        }
        return result
    }
}
