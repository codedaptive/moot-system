// PostgreSQLStorage+DatasetStore.swift
//
// PostgreSQLStorage DatasetStore surface.

import Foundation
import SubstrateTypes
import PersistenceKit
@preconcurrency import PostgresNIO
import Logging

// MARK: - DatasetStore surface

extension PostgreSQLStorage {
    /// Returns a `PostgreSQLDatasetStore` backed by this storage's `backend`.
    ///
    /// Overrides the default `featureGated` throw from the `Storage` protocol
    /// extension — PostgreSQL has a conformance. The store is lightweight (no
    /// connection acquired here; connections are checked out per operation from
    /// the shared pool). Creating the store is therefore synchronous and cheap.
    public var datasetStore: any DatasetStore {
        get throws {
            PostgreSQLDatasetStore(backend: backend, cache: rowStore as? CachingRowStore)
        }
    }
}
