// MigrateFailureDeclarationsRawFixtures.swift
// MigrateFailureDeclarationsSQLiteTests setup: the storage and the raw connection reads and writes.

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport
import SQLCipher
import Testing

extension MigrateFailureDeclarationsSQLiteTests {

    func makeStorage(_ url: URL) throws -> SQLiteStorage {
        try SQLiteStorage(configuration: EstateConfiguration(
            estateID: UUID(),
            backend: .sqlite(url: url, busyTimeout: 5.0)
        ))
    }

    /// The first column of every row `sql` returns, read through a raw connection
    /// to the file at `url`. The check reads what is on disk, not what the backend
    /// reports about itself.
    func rawNames(at url: URL, _ sql: String) throws -> [String] {
        var db: OpaquePointer?
        let opened = try SQLiteOpen.sqliteOpenV2(url.path, &db, SQLITE_OPEN_READWRITE, nil)
        defer { sqlite3_close(db) }
        guard opened == SQLITE_OK else {
            throw StorageError.backendError(underlying: "raw catalog open failed: \(opened)")
        }
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        guard prepared == SQLITE_OK else {
            throw StorageError.backendError(underlying: "raw catalog prepare failed: \(prepared)")
        }
        var names: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            names.append(String(cString: sqlite3_column_text(statement, 0)))
        }
        return names
    }

    /// Runs `sql` on a raw connection to the file at `url`, outside the storage. The
    /// storage's registry is not told: raw SQL does not add or update registration, so
    /// any pre-existing registration remains unchanged.
    func rawExecute(at url: URL, _ sql: String) throws {
        var db: OpaquePointer?
        let opened = try SQLiteOpen.sqliteOpenV2(url.path, &db, SQLITE_OPEN_READWRITE, nil)
        defer { sqlite3_close(db) }
        guard opened == SQLITE_OK else {
            throw StorageError.backendError(underlying: "raw open failed: \(opened)")
        }
        let result = sqlite3_exec(db, sql, nil, nil, nil)
        guard result == SQLITE_OK else {
            throw StorageError.backendError(underlying: "raw exec failed: \(result)")
        }
    }
}
