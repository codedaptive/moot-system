// PostgreSQLStorage.swift
//
// PostgreSQL backend per the PersistenceKit storage surface.

import Foundation
import SubstrateTypes
import PersistenceKit
// ─────────────────────────────────────────────────────────────────
// DO NOT REIMPLEMENT SUBSTRATE MATH.
//
// The substrate publishes conformance-gated, byte-identical
// Swift+Rust implementations of every primitive listed in
// docs/engineering/HARNESS_REFERENCE.md. If you
// need SimHash, Hamming, OR-reduce, Fingerprint256 ops, HammingNN
// top-K, HLC, AuditGate, MatrixDecay, AuditLogFold, Bradley-Terry,
// NMF, FFT, eigenvalue centrality, or any other substrate primitive,
// it's already in SubstrateTypes / SubstrateKernel / SubstrateML.
// CI catches drift four ways. See packages/libs/Substrate{Types,
// ─────────────────────────────────────────────────────────────────
@preconcurrency import PostgresNIO
import Logging

public final class PostgreSQLStorage: Storage, Sendable {
    /// The schema every PostgreSQL estate's tables live in (ruling R-10).
    /// One database is one estate, as a SQLite estate is one file: the
    /// connection string names the estate, and the schema name carries no
    /// estate ID, so every open of the same database reaches the same data.
    /// `EstateConfiguration.estateID` is not read by this backend.
    public static let estateSchemaName = "moot"

    /// The schema `archiveEstateIDSchemas()` moves pre-R-10 `pk_<estate id>`
    /// schemas' relations into, under `a_<md5>` names. Declared here so the
    /// upgrade and this kit agree on the name. The archive creates it on the
    /// first move; a database with no `pk_<...>` schema never gets it.
    public static let archiveSchemaName = "moot_archive"

    /// The manifest table in `archiveSchemaName`: one row per archived
    /// relation, holding its archived name, source schema, source name and
    /// relkind.
    public static let archiveManifestTableName = "_moot_archive_manifest"

    public let configuration: EstateConfiguration
    let pool: PostgreSQLPool
    let backend: PostgreSQLBackend
    public let rowStore: any RowStore
    public let blobStore: any BlobStore
    public let auditLog: any AuditLog
    public let observer: any StorageObserver
    let cacheInvalidator: CacheInvalidator?

    public init(configuration: EstateConfiguration) {
        precondition({
            if case .postgresql = configuration.backend { return true }
            return false
        }(), "PostgreSQLStorage requires .postgresql backend configuration")
        self.configuration = configuration

        guard case let .postgresql(cs, ps, ct, it) = configuration.backend else {
            fatalError("unreachable")
        }
        // One database is one estate (R-10): the pool creates the fixed
        // estate schema if absent and pins every connection's search_path
        // to it, with `public` kept on the path so shared extensions resolve.
        let pool = PostgreSQLPool(
            connectionString: cs,
            poolSize: ps,
            connectionTimeout: ct,
            idleTimeout: it,
            estateSchema: Self.estateSchemaName
        )
        self.pool = pool
        let registry = PostgreSQLObserverRegistry()
        let backend = PostgreSQLBackend(
            pool: pool, encryptionConfig: configuration.encryptionConfig, observerRegistry: registry)
        self.backend = backend
        let baseRowStore = PostgreSQLRowStore(backend: backend)
        self.observer = PostgreSQLObserver(registry: registry)
        // Wrap in the LRU hot-tier decorator when caching is enabled. The
        // disabled path (the default) hands out the plain row store —
        // callers receive an `any RowStore` either way.
        if configuration.cacheConfig.enabled {
            let cache = CachingRowStore(backing: baseRowStore, config: configuration.cacheConfig)
            self.rowStore = cache
            self.cacheInvalidator = CacheInvalidator(cache: cache, changes: registry.registerAllTables())
        } else {
            self.rowStore = baseRowStore
            self.cacheInvalidator = nil
        }
        self.blobStore = PostgreSQLBlobStore(backend: backend)
        self.auditLog = PostgreSQLAuditLog(backend: backend)
    }
}
