/// What ``TrainingModel/removeShoe(id:asOf:)`` did.
public enum ShoeRemoval: Sendable, Equatable {
    /// The pair was never worn, so it is gone.
    case deleted
    /// Activities were done in the pair, so it is kept, retired.
    case retired
}
