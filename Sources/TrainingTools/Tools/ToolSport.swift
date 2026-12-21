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
