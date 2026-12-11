import Foundation

/// A pair of the athlete's shoes (IOS-145).
public struct Shoe: Identifiable, Sendable, Codable, Hashable {
    /// A stable identifier, what ``Activity/shoeID`` refers to.
    public let id: UUID
    /// What the athlete calls the pair; empty to call it by its make and model (see ``displayName``).
    public var name: String
    /// Who makes the shoes, e.g. "Asics"; empty when not given.
    public var brand: String
    /// The shoe model without its version, e.g. "Speedgoat"; empty when not given.
    public var model: String
    /// Which version of the model, e.g. "6"; empty when not given.
    public var version: String
    /// The distance already run in them when they were added, in meters.
    public var startingDistanceMeters: Double
    /// When the pair was added. A new activity gets a default pair only when it isn't much older than this, so
    /// that importing a history doesn't put all of it on today's shoes.
    public let addedDate: Date
    /// When the pair was retired, or `nil` while in use. A retired pair keeps its distance but isn't offered.
    public var retiredDate: Date?
    /// The kinds of workout this pair is worn for by default. A kind has at most one pair.
    public var defaultKinds: Set<ShoeKind>

    /// What to call the pair: ``name``, or else the brand, model and version.
    public var displayName: String {
        name.isEmpty ? [brand, model, version].filter { !$0.isEmpty }.joined(separator: " ") : name
    }

    /// Whether the pair is retired.
    public var isRetired: Bool { retiredDate != nil }

    /// Creates a pair of shoes.
    ///
    /// - Parameters:
    ///   - id: A stable identifier; defaults to a new one.
    ///   - name: What the athlete calls them; empty to go by brand and model.
    ///   - brand: Who makes them; defaults to not given.
    ///   - model: The shoe model; defaults to not given.
    ///   - version: The model's version; defaults to not given.
    ///   - startingDistanceMeters: The distance already on them; defaults to none.
    ///   - addedDate: When they were added; defaults to now.
    ///   - retiredDate: When they were retired; defaults to still in use.
    ///   - defaultKinds: The kinds of workout they are the default for; defaults to none.
    public init(
        id: UUID = UUID(), name: String = "", brand: String = "", model: String = "", version: String = "",
        startingDistanceMeters: Double = 0, addedDate: Date = .now,
        retiredDate: Date? = nil, defaultKinds: Set<ShoeKind> = []
    ) {
        self.id = id
        self.name = name
        self.brand = brand
        self.model = model
        self.version = version
        self.startingDistanceMeters = startingDistanceMeters
        self.addedDate = addedDate
        self.retiredDate = retiredDate
        self.defaultKinds = defaultKinds
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, brand, model, version, startingDistanceMeters, addedDate, retiredDate, defaultKinds
    }

    /// Decodes a pair, leaving out a kind a newer version added rather than failing.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        brand = try container.decodeIfPresent(String.self, forKey: .brand) ?? ""
        model = try container.decodeIfPresent(String.self, forKey: .model) ?? ""
        version = try container.decodeIfPresent(String.self, forKey: .version) ?? ""
        startingDistanceMeters = try container.decodeIfPresent(Double.self, forKey: .startingDistanceMeters) ?? 0
        addedDate = try container.decode(Date.self, forKey: .addedDate)
        retiredDate = try container.decodeIfPresent(Date.self, forKey: .retiredDate)
        let kinds = try container.decodeIfPresent([String].self, forKey: .defaultKinds) ?? []
        defaultKinds = Set(kinds.compactMap(ShoeKind.init(rawValue:)))
    }
}
