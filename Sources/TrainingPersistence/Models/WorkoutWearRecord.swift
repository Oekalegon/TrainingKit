import TrainingCore
import Foundation
import SwiftData

/// The persisted row for a ``Shoe`` (IOS-145): a JSON payload plus its id, as ``WorkoutTemplateRecord``.
///
/// The name is not "ShoeRecord" because a new model's name has to sort after every existing one's; see
/// ``TrainingPersistenceContainer/modelTypes``.
@Model
public final class WorkoutWearRecord {
    /// Mirrors `Shoe.id`.
    public var id: UUID = UUID()
    /// The JSON-encoded `Shoe`.
    var payload: Data = Data()

    init(id: UUID, payload: Data) {
        self.id = id
        self.payload = payload
    }
}

extension WorkoutWearRecord {
    /// Creates a record by encoding `shoe`.
    ///
    /// - Parameter shoe: The pair to persist.
    public convenience init(shoe: Shoe) throws {
        self.init(id: shoe.id, payload: try PersistenceCoding.encode(shoe))
    }

    /// Decodes `payload` back into a `Shoe`.
    public func toShoe() throws -> Shoe {
        try PersistenceCoding.decode(Shoe.self, from: payload)
    }

    /// Replaces this record's `payload` with `shoe`'s, leaving `id` unchanged.
    ///
    /// - Parameter shoe: The pair to update this record from.
    public func update(from shoe: Shoe) throws {
        payload = try PersistenceCoding.encode(shoe)
    }
}
