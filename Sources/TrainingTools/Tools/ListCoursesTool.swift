import Foundation
import TrainingCore

/// `list_courses`: the stored courses by name, so that one can be chosen for a race (KIT-26).
///
/// Only the id, name and length leave: never the line, which says where the athlete will be.
public struct ListCoursesTool: TrainingTool {
    /// The page.
    public struct Input: ToolInput {
        /// The most courses to return, at most 100, which is also the default.
        public var limit: Int?
        /// How many to skip: the `nextOffset` of the page before.
        public var offset: Int?

        public init(limit: Int? = nil, offset: Int? = nil) {
            self.limit = limit
            self.offset = offset
        }

        public static let example = Input(limit: 100, offset: 0)
    }

    /// One course.
    public struct Item: Codable, Sendable, Equatable {
        public var id: UUID
        public var name: String
        public var distanceMeters: Double
    }

    /// What the tool returns.
    public struct Output: Codable, Sendable, Equatable {
        public var courses: [Item]
        /// How many there are in all.
        public var matched: Int
        /// Whether later ones remain after these.
        public var truncated: Bool
        /// The `offset` for the next page; `nil` on the last.
        public var nextOffset: Int?
    }

    public static let name = "list_courses"
    public static let description = "The athlete's courses (routes of runs still to come), by name: id, name and distance, a page at a time."
    public static let isMutating = false

    /// The most courses returned.
    public static let maximumItems = 100

    public init() {}

    public func run(_ input: Input, context: ToolContext) async throws -> Output {
        let found = (try await context.stores.courseStore?.courseSummaries() ?? [])
            .sorted {
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
            }
        let page = ToolPage(found, offset: input.offset, limit: input.limit, default: Self.maximumItems, maximum: Self.maximumItems)
        let items = page.items.map { Item(id: $0.id, name: $0.name, distanceMeters: $0.distanceMeters) }
        return Output(courses: items, matched: found.count, truncated: page.nextOffset != nil, nextOffset: page.nextOffset)
    }
}
