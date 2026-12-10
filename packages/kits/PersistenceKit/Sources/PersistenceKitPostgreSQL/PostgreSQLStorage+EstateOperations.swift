// PostgreSQLStorage+EstateOperations.swift
//
// PostgreSQLStorage inventory snapshot and estate-ID schema archive.

import Foundation
import SubstrateTypes
import PersistenceKit
@preconcurrency import PostgresNIO
import Logging

extension PostgreSQLStorage {

    public func captureInventorySnapshot(limits: InventorySnapshotLimits) async throws -> InventorySnapshot {
        try await backend.captureInventorySnapshot(limits: limits)
    }

    /// Move every pre-R-10 `pk_<estate id>` schema's relations into
    /// `archiveSchemaName` under `a_<md5>` names, and return one entry per
    /// relation moved (indexes and sequences included), sorted by source
    /// schema then source name in byte order. Needs no prior open or migrate.
    /// A database with no such schema is left as it is. A second call moves
    /// nothing and returns an empty array.
    public func archiveEstateIDSchemas() async throws -> [ArchivedRelation] {
        try await backend.archiveEstateIDSchemas()
    }
}
