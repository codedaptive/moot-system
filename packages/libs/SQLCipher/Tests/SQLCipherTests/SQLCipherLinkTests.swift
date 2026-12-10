// SQLCipherLinkTests.swift
//
// The product links the codec build of the engine, not plain SQLite: a keyed
// in-memory database reports a SQLCipher version, and a file written with a
// key does not start with the plaintext SQLite header.

import Foundation
import SQLCipher
import Testing

@Suite("SQLCipher product")
struct SQLCipherLinkTests {

    /// Run `sql` and return the first column of the first row as text.
    private func scalar(_ db: OpaquePointer, _ sql: String) -> String? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, let text = sqlite3_column_text(stmt, 0) else { return nil }
        return String(cString: text)
    }

    @Test func theEngineIsSQLCipher() throws {
        var db: OpaquePointer?
        #expect(sqlite3_open(":memory:", &db) == SQLITE_OK)
        let handle = try #require(db)
        defer { sqlite3_close(handle) }
        let version = scalar(handle, "PRAGMA cipher_version")
        #expect(version?.isEmpty == false, "PRAGMA cipher_version answers only on a SQLCipher build")
    }

    /// The engine version pins for the vendored amalgamation: the
    /// codec is SQLCipher 4.16.0 community and the SQLite core is 3.53.1, as
    /// compiled from packages/libs/SQLCipher/Sources/SQLCipher/sqlite3.c. The
    /// Rust port asserts the same two strings in its engine-version tests, so a
    /// bump of the vendored copy must move both ports' pins together.
    @Test func theVendoredEngineIsSQLCipher4_16_0OnSQLite3_53_1() throws {
        var db: OpaquePointer?
        #expect(sqlite3_open(":memory:", &db) == SQLITE_OK)
        let handle = try #require(db)
        defer { sqlite3_close(handle) }
        #expect(
            scalar(handle, "PRAGMA cipher_version") == "4.16.0 community",
            "PRAGMA cipher_version must be \"4.16.0 community\" (the vendored copy at packages/libs/SQLCipher/Sources/SQLCipher/sqlite3.c)"
        )
        #expect(
            scalar(handle, "select sqlite_version()") == "3.53.1",
            "sqlite_version() must be \"3.53.1\" (SQLITE_VERSION of the vendored copy at packages/libs/SQLCipher/Sources/SQLCipher/sqlite3.c)"
        )
    }

    @Test func aKeyedFileIsNotPlaintext() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sqlcipher-link-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("keyed.sqlite")
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        let handle = try #require(db)
        #expect(sqlite3_exec(handle, "PRAGMA key = 'link-test'; CREATE TABLE t(x); INSERT INTO t VALUES (1);", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(handle)
        let header = try Data(contentsOf: url).prefix(16)
        #expect(header != Data("SQLite format 3\u{0}".utf8), "the keyed file is encrypted")
    }
}
