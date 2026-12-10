// StorageMaintenanceFixtures.swift
// StorageMaintenanceTests setup: the estate, its schema, the churn, file modes and the foreign-geometry file.

import Testing
import Foundation
import PersistenceKit
import PersistenceKitInMemory
import SQLCipher
import PersistenceKitTestSupport
@testable import PersistenceKitSQLite

extension StorageMaintenanceTests {

    func makeStorage() throws -> (SQLiteStorage, URL) {
        let dir = try PersistenceScratchDirectory.directory("pk-maintenance")
        let dbURL = dir.appendingPathComponent("estate.sqlite")
        let storage = try SQLiteStorage(configuration: EstateConfiguration(
            estateID: UUID(),
            backend: .sqlite(url: dbURL, busyTimeout: 5.0)))
        return (storage, dbURL)
    }

    var schema: SchemaDeclaration {
        SchemaDeclaration(
            kitID: "MaintenanceTestKit",
            version: 1,
            tables: [TableDeclaration(
                name: "bulk",
                columns: [.text("row_id"), .text("payload")],
                primaryKey: ["row_id"])])
    }

    /// Fill the bulk table with ~2 MB of rows, then delete every row —
    /// the deleted pages land on the freelist, NOT back on the filesystem.
    func churn(_ storage: SQLiteStorage) async throws {
        let blob = String(repeating: "x", count: 4096)
        for index in 0..<500 {
            _ = try await storage.rowStore.insert(
                table: "bulk",
                values: ["row_id": .text("row-\(index)"), "payload": .text(blob)])
        }
        _ = try await storage.rowStore.delete(table: "bulk", where: .isTrue)
    }

    /// POSIX mode bits of the file at `path`, or nil when it does not exist.
    func posixMode(_ path: String) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions] as? Int
    }

    /// Build a plaintext SQLite file with reserved-bytes-per-page = 12 (Apple's
    /// SEE-provisioned sqlite3 sets this for per-page IVs) BEFORE any data write.
    /// Byte 20 of the file header is only settable on an empty database, so the
    /// PRAGMA runs first and a checkpoint materializes the header.
    func makeForeignGeometryFile(at url: URL, rows: Int) throws {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        guard try SQLiteOpen.sqliteOpenV2(url.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            throw StorageError.backendError(underlying: "fixture: open failed")
        }
        defer { sqlite3_close(handle) }
        // SQLITE_FCNTL_RESERVE_BYTES (opcode 38, sqlite3.h:1279) is the only way to
        // set the per-page reserve, and it must run before the first page write so the
        // value lands in file-header byte 20 — there is no equivalent PRAGMA. This is
        // exactly what Apple's SEE-provisioned sqlite3 does.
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
                    underlying: "fixture: \(sql) — \(String(cString: sqlite3_errmsg(handle)))")
            }
        }
        // Enough payload that the WAL and the page cache are genuinely populated:
        // the defect under test only bites when the connection holds live WAL/SHM
        // state, which a handful of rows does not produce.
        let blob = String(repeating: "x", count: 4096)
        sqlite3_exec(handle, "BEGIN", nil, nil, nil)
        for index in 0..<rows {
            let sql = "INSERT INTO bulk VALUES ('row-\(index)', '\(blob)');"
            guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
                throw StorageError.backendError(underlying: "fixture: insert \(index)")
            }
        }
        sqlite3_exec(handle, "COMMIT", nil, nil, nil)
        sqlite3_exec(handle, "DELETE FROM bulk;", nil, nil, nil)  // pages → freelist
        sqlite3_exec(handle, "PRAGMA wal_checkpoint(TRUNCATE);", nil, nil, nil)
    }
}
