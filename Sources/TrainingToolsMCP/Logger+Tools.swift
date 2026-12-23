import os

extension Logger {
    /// What clients of the tool server asked for, and what went wrong keeping track of it.
    static let tools = Logger(subsystem: "TrainingKit", category: "Tools")
}
