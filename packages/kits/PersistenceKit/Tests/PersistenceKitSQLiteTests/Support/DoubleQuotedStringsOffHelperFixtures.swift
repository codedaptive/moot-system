// DoubleQuotedStringsOffHelperFixtures.swift
// DoubleQuotedStringsOffTests setup: row reads, the backendError capture and the reserve-12 fixture.

import Testing
import Foundation
import CryptoKit
import PersistenceKit
import PersistenceKitTestSupport
import PersistenceKitSQLiteConfig
@testable import PersistenceKitSQLite
import SQLCipher

extension DoubleQuotedStringsOffTests {

    // MARK: - Helpers

    /// The first `columns` integer values of the first row `sql` returns, or an
    /// empty array when it returns none. The statement is finalized before this
    /// returns, so no read is open when the caller runs VACUUM.
    func int64Row(_ connection: SQLiteConnection, _ sql: String, columns: Int32) throws -> [Int64] {
        let stmt = try connection.prepare(sql)
        defer { stmt.finalize() }
        guard try stmt.step() else { return [] }
        return (0..<columns).map { stmt.columnInt64($0) }
    }

    /// The underlying text of the `StorageError.backendError` that `body` throws,
    /// or nil when it returns. Any other error records an issue, even if its text
    /// contains the SQLite message the caller expects.
    func backendFailure<T>(_ body: () async throws -> T) async -> String? {
        do {
            _ = try await body()
            return nil
        } catch StorageError.backendError(underlying: let underlying) {
            return underlying
        } catch {
            Issue.record("expected StorageError.backendError, got \(error)")
            return "not a backendError: \(error)"
        }
    }

    /// Text for a failure message: the failure, or a note that the call returned.
    func describe(_ failure: String?) -> String {
        failure ?? "no error (the call returned)"
    }

    /// Writes a plaintext SQLite file whose per-page reserve is 12 bytes, the foreign
    /// geometry that `normalizeGeometry` repairs. `SQLITE_FCNTL_RESERVE_BYTES` must
    /// run before the first page write, and there is no PRAGMA for it. The payload
    /// keeps the WAL and page cache populated.
    func makeReserveTwelveFixture(at url: URL, rows: Int) throws {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        guard try SQLiteOpen.sqliteOpenV2(url.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            throw StorageError.backendError(underlying: "fixture: open failed")
        }
        defer { sqlite3_close(handle) }
        var reserve: Int32 = 12
        guard sqlite3_file_control(handle, nil, SQLITE_FCNTL_RESERVE_BYTES, &reserve) == SQLITE_OK else {
            throw StorageError.backendError(underlying: "fixture: SQLITE_FCNTL_RESERVE_BYTES failed")
        }
        for sql in [
            "PRAGMA journal_mode = WAL;",
            "CREATE TABLE bulk (row_id TEXT PRIMARY KEY, payload TEXT);",
        ] {
            guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
                throw StorageError.backendError(
                    underlying: "fixture: \(sql) - \(String(cString: sqlite3_errmsg(handle)))")
            }
        }
        let blob = String(repeating: "x", count: 4096)
        sqlite3_exec(handle, "BEGIN", nil, nil, nil)
        for index in 0..<rows {
            let sql = "INSERT INTO bulk VALUES ('row-\(index)', '\(blob)');"
            guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
                throw StorageError.backendError(underlying: "fixture: insert \(index)")
            }
        }
        sqlite3_exec(handle, "COMMIT", nil, nil, nil)
        sqlite3_exec(handle, "DELETE FROM bulk;", nil, nil, nil)
        sqlite3_exec(handle, "PRAGMA wal_checkpoint(TRUNCATE);", nil, nil, nil)
    }
}
