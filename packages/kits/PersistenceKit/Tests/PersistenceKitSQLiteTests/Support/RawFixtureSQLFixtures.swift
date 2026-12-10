// RawFixtureSQLFixtures.swift
// Fixture SQL on a raw connection: SchemaLedgerVersionSQLiteTests and OpenExistingSQLiteTests use it.

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import SQLCipher

/// Execute fixture SQL on a raw connection, without creating a storage ledger or
/// registering tables. `sql` is written by the test code, never input from outside.
func executeRawFixtureSQL(_ sql: String, at url: URL) throws {
    var db: OpaquePointer?
    let rc = try SQLiteOpen.sqliteOpenV2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
    defer { sqlite3_close(db) }
    guard rc == SQLITE_OK, let db else {
        throw StorageError.backendError(underlying: "fixture open failed: \(rc)")
    }
    guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
        throw StorageError.backendError(underlying: String(cString: sqlite3_errmsg(db)))
    }
}
