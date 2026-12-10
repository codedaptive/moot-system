// RowOpProbeStorage.Refusal: the error case a refused operation throws.

import Foundation
@testable import ConvergenceKitFederation
@testable import ConvergenceKit
import SubstrateTypes
import PersistenceKit

extension RowOpProbeStorage {
    /// The error case a refused operation throws. The read-failure gates run
    /// under both: a refused read must keep a held record queued whatever its
    /// case, and only a refused applying write may drop it.
    enum Refusal: String, Sendable, CaseIterable {
        case invalidQuery, constraintViolation

        var error: StorageError {
            switch self {
            case .invalidQuery: return .invalidQuery(detail: RowOpProbeStorage.refusalDetail)
            case .constraintViolation: return .constraintViolation(detail: RowOpProbeStorage.refusalDetail)
            }
        }
    }
}
