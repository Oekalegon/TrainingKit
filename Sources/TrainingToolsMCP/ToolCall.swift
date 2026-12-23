import Foundation
import TrainingTools

/// One `tools/call` a client made, as kept for the athlete to read (KIT-23).
public struct ToolCall: Codable, Sendable, Equatable {
    public var date: Date
    /// The tool's name, or `unknown` for a name no tool has.
    public var tool: String
    /// The arguments, redacted with ``redacted(_:schema:)``.
    public var arguments: [String: String]
    /// Whether the client got a result rather than an error.
    public var succeeded: Bool
    /// The bytes of the result sent; 0 for an error.
    public var resultBytes: Int

    public init(date: Date, tool: String, arguments: [String: String], succeeded: Bool, resultBytes: Int) {
        self.date = date
        self.tool = tool
        self.arguments = arguments
        self.succeeded = succeeded
        self.resultBytes = resultBytes
    }

    /// The arguments as they may be written down: dates, ids, numbers and short words as they are, anything else as `…`.
    ///
    /// A model can put any text in an argument, so only arguments the tool declares are kept, and only values without
    /// spaces and no longer than an id.
    ///
    /// - Parameters:
    ///   - arguments: The arguments object of the call, as JSON values.
    ///   - schema: The tool's input schema, which names the arguments to keep.
    public static func redacted(_ arguments: [String: Any], schema: JSONSchema) -> [String: String] {
        guard case .object(let properties, _, _) = schema else { return [:] }
        var result: [String: String] = [:]
        for (key, value) in arguments where properties[key] != nil {
            if let list = value as? [Any] {
                result[key] = list.prefix(10).map(word).joined(separator: ",")
            } else {
                result[key] = word(value)
            }
        }
        return result
    }

    private static func word(_ value: Any) -> String {
        if let number = value as? NSNumber { return number.stringValue }
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        guard let text = value as? String, !text.isEmpty, text.count <= 36, text.allSatisfy(allowed.contains) else { return "…" }
        return text
    }
}
