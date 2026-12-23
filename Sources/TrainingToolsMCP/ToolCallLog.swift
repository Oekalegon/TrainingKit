import Foundation
import os

/// The tool calls of the last while, in a file on this device, so the athlete can see what a client asked for.
///
/// It holds no results. A file that can't be read counts as empty, and a failure to write is logged and otherwise ignored:
/// a call is never refused because it couldn't be written down.
public actor ToolCallLog {
    /// The most calls kept; the oldest go first.
    public static let defaultCapacity = 500

    private let file: URL
    private let capacity: Int
    private var calls: [ToolCall]

    /// Opens the log kept in `file`, creating its folder on the first call written.
    public init(file: URL, capacity: Int = ToolCallLog.defaultCapacity) {
        self.file = file
        self.capacity = max(capacity, 1)
        calls = (try? JSONDecoder().decode([ToolCall].self, from: Data(contentsOf: file))) ?? []
    }

    /// Adds `call` and writes the log.
    public func record(_ call: ToolCall) {
        calls.append(call)
        if calls.count > capacity { calls.removeFirst(calls.count - capacity) }
        write()
    }

    /// The calls kept, newest first.
    public func entries() -> [ToolCall] { calls.reversed() }

    /// Forgets every call.
    public func clear() {
        calls = []
        write()
    }

    private func write() {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(calls).write(to: file, options: .atomic)
        } catch {
            Logger.tools.error("The tool-call log wasn't written: \(error.localizedDescription, privacy: .public)")
        }
    }
}
