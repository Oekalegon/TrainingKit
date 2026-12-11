import Foundation

/// Storage contract for the athlete's shoes (IOS-145).
public protocol ShoeStore: Sendable {
    /// Every pair, retired ones included.
    func shoes() async throws -> [Shoe]

    /// Inserts new pairs or replaces existing ones matched by `id`.
    func upsert(_ shoes: [Shoe]) async throws

    /// Removes the pair with this id, if any.
    func deleteShoe(id: UUID) async throws
}
