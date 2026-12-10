// PostgreSQLBackend+SchemaVersionMeta.swift
//
// PostgreSQLBackend schema-version reads and writes in _storagekit_meta.

import Foundation
import SubstrateTypes
import PersistenceKit
@preconcurrency import PostgresNIO
import Logging

extension PostgreSQLBackend {

    /// Read the global (no-arg) schema version from the `schema_version` meta key.
    func readSchemaVersion(connection: PostgresConnection) async throws -> Int {
        try await readSchemaVersion(key: "schema_version", connection: connection)
    }

    /// Read the per-kit schema version. The key is `schema_version:<kitID>` — a
    /// composite form that avoids a new table while keeping per-kit isolation in
    /// the existing `_storagekit_meta` key-value table.
    func readSchemaVersion(kitID: String, connection: PostgresConnection) async throws -> Int {
        try await readSchemaVersion(key: "schema_version:\(kitID)", connection: connection)
    }

    func readSchemaVersion(key: String, connection: PostgresConnection) async throws -> Int {
        let rows = try await connection.executeParameterized(
            "SELECT \"value\" FROM \"_storagekit_meta\" WHERE \"key\" = $1",
            bindings: [.text(key)],
            logger: logger
        )
        // 0 only when the table holds no row for the key. A missing table is a
        // server error here; callers that accept an absent ledger probe for it
        // first (`schemaLedgerVersion(for:)`). A stored value that is not a
        // 32-bit integer raises: reading it as 0 would replay the ladder from
        // the start.
        for try await row in rows {
            let access = row.makeRandomAccess()
            let text = try? access["value"].decode(String?.self, context: .default)
            guard let s = text ?? nil, let v = Int32(s).map(Int.init) else {
                throw StorageError.corruptStoredValue(table: "_storagekit_meta", column: "value",
                                                      storedText: "\(key) does not read as an integer")
            }
            return v
        }
        return 0
    }

    /// Write the per-kit schema version under key `schema_version:<kitID>`.
    func writeSchemaVersion(_ v: Int, kitID: String, connection: PostgresConnection) async throws {
        try await writeSchemaVersion(v, key: "schema_version:\(kitID)", connection: connection)
    }

    func writeSchemaVersion(_ v: Int, key: String, connection: PostgresConnection) async throws {
        try await connection.executeDrained("""
            INSERT INTO "_storagekit_meta" ("key", "value") VALUES ($1, $2)
            ON CONFLICT ("key") DO UPDATE SET "value" = EXCLUDED."value"
            """, bindings: [.text(key), .text(String(v))], logger: logger)
    }
}
