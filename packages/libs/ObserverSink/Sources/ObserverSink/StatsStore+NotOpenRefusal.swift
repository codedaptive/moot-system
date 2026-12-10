// StatsStore+NotOpenRefusal.swift
//
// StatsStore.notOpenReason and StatsStore.isNotOpenRefusal(_:): the not-open refusal's reason and the predicate that recognises it.

import PersistenceKit

extension StatsStore {
    /// The reason carried by the refusal every public I/O method throws when
    /// this instance is not open (before `open()` succeeds, or after `close()`).
    ///
    /// The refusal is `StorageError.backendUnavailable(reason: notOpenReason)`.
    /// The text is byte-identical to the Rust port's `StatsStore::NOT_OPEN_REASON`.
    public static let notOpenReason =
        "StatsStore is not open: call open() before any read or write; a closed store cannot be reopened"

    /// Whether `error` is the not-open refusal a `StatsStore` throws.
    ///
    /// True only for `StorageError.backendUnavailable` whose reason is exactly
    /// `notOpenReason`; any other reason, any other `StorageError` case and any
    /// other error type give `false`. `PersistenceStatsSink` uses this to tell a
    /// store that is not open apart from a transient I/O failure.
    ///
    /// - Parameter error: The error to classify.
    /// - Returns: `true` when `error` is the not-open refusal.
    public static func isNotOpenRefusal(_ error: any Error) -> Bool {
        guard let storageError = error as? StorageError,
              case let .backendUnavailable(reason) = storageError
        else { return false }
        return reason == notOpenReason
    }
}
