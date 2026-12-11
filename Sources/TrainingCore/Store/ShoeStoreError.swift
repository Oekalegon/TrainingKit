/// Why a shoe operation on ``TrainingModel`` failed.
public enum ShoeStoreError: Error, Sendable, Equatable {
    /// The model's ``StoreSet`` has no ``ShoeStore``.
    case notConfigured
}
