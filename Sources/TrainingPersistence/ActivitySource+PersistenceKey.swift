import TrainingCore
import Foundation

extension ActivitySource {
    /// A stable string key for querying `ActivityRecord.sourceKey`.
    ///
    /// `ActivityStore.activity(source:)`/`deleteActivity(source:)` need to look up a record by its
    /// `ActivitySource`, but a SwiftData `#Predicate` can't inspect fields inside an opaque `Data`
    /// payload — so this key is stored as its own indexed column alongside the encoded payload.
    var persistenceKey: String {
        switch self {
        case .healthKit(let uuid):
            return "healthKit:\(uuid.uuidString)"
        case .fitFile(let url):
            // Two URLs can refer to the same file while differing in representation (trailing
            // slash, symlink, percent-encoding) — resolvingSymlinksInPath() is Foundation's own
            // recommended normalization for comparing file URLs, so two spellings of the same
            // file dedupe to the same key instead of silently producing two records for one import.
            return "fitFile:\(url.resolvingSymlinksInPath().absoluteString)"
        case .manual:
            return "manual"
        case .testing:
            return "testing"
        }
    }

    /// The source `persistenceKey` was made from, or `nil` for a key it never makes. A `.fitFile` key
    /// gives back the normalized URL the key holds, which may be spelled differently from the URL it
    /// was made from but names the same file.
    ///
    /// - Parameter key: A stored `ActivityRecord.sourceKey`.
    init?(persistenceKey key: String) {
        if key == ActivitySource.manual.persistenceKey {
            self = .manual
        } else if key == ActivitySource.testing.persistenceKey {
            self = .testing
        } else if key.hasPrefix("healthKit:"), let uuid = UUID(uuidString: String(key.dropFirst("healthKit:".count))) {
            self = .healthKit(uuid)
        } else if key.hasPrefix("fitFile:"), let url = URL(string: String(key.dropFirst("fitFile:".count))) {
            self = .fitFile(url)
        } else {
            return nil
        }
    }

    /// Persistence keys for sources with no natural key of their own (see
    /// ``ActivitySource/hasNaturalKey``), so code working with `ActivityRecord.sourceKey` strings
    /// can exclude them without decoding the payload back into an `ActivitySource`.
    static let keysWithoutNaturalKey: Set<String> = Set([ActivitySource.manual, .testing].map(\.persistenceKey))
}
