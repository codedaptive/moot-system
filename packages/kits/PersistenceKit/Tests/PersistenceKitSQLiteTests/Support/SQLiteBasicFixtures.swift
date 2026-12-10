// SQLiteBasicFixtures.swift
// SQLiteBasicTests setup: the storage, the drawers schema and the raw migration-ledger SQL.

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
@testable import PersistenceKitSQLite
import SQLCipher
import PersistenceKitTestSupport

extension SQLiteBasicTests {

    func makeStorage() throws -> SQLiteStorage {
        let dbURL = PersistenceScratchDirectory.url("test.sqlite")
        return try SQLiteStorage(configuration: EstateConfiguration(
            estateID: UUID(),
            backend: .sqlite(url: dbURL, busyTimeout: 5.0)
        ))
    }

    func makeSchema(version: Int = 1) -> SchemaDeclaration {
        SchemaDeclaration(
            kitID: "TestKit",
            version: version,
            tables: [
                TableDeclaration(
                    name: "drawers",
                    columns: [
                        .uuid("row_id"),
                        .bitmap("adjective"),
                        .bitmap("operational"),
                        .bitmap("provenance"),
                        .text("verbatim"),
                        .timestamp("captured_at")
                    ],
                    primaryKey: ["row_id"]
                )
            ]
        )
    }

    func rawExec(_ dbURL: URL, _ sql: String) throws {
        var db: OpaquePointer?
        let rc = try SQLiteOpen.sqliteOpenV2(dbURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        defer { sqlite3_close(db) }
        guard rc == SQLITE_OK, let db else {
            throw StorageError.backendError(underlying: "raw ledger exec open failed: \(rc)")
        }
        var errMsg: UnsafeMutablePointer<CChar>?
        let exec = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if exec != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? "raw ledger exec failed"
            sqlite3_free(errMsg)
            throw StorageError.backendError(underlying: message)
        }
    }

    func rawMigrationTimestamp(_ dbURL: URL) throws -> (storageClass: String, value: String) {
        var db: OpaquePointer?
        let rc = try SQLiteOpen.sqliteOpenV2(dbURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        defer { sqlite3_close(db) }
        guard rc == SQLITE_OK, let db else {
            throw StorageError.backendError(underlying: "raw ledger read open failed: \(rc)")
        }
        var statement: OpaquePointer?
        let sql = "SELECT typeof(\"applied_at\"), \"applied_at\" FROM \"_storagekit_migrations\" WHERE \"kit_id\" = 'TestKit'"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw StorageError.backendError(underlying: "raw ledger read prepare failed")
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW,
              let storageClass = sqlite3_column_text(statement, 0),
              let value = sqlite3_column_text(statement, 1)
        else {
            throw StorageError.backendError(underlying: "raw ledger row missing")
        }
        return (String(cString: storageClass), String(cString: value))
    }
}
