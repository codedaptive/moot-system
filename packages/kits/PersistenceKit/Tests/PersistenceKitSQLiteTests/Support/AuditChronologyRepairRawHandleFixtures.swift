// AuditChronologyRepairRawHandleFixtures.swift
// AuditChronologyRepairTests setup: raw fixture handles.

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
import PersistenceKitTestSupport
import PersistenceKitSQLiteConfig
@testable import PersistenceKitSQLite
import SQLCipher

extension AuditChronologyRepairTests {

    // MARK: - Raw handles

    /// A fixture handle routed through the production open, which disables DQS before
    /// any statement runs. This supports fresh fixtures and mutations of historical copies.
    static func openRawFixture(_ url: URL) throws -> OpaquePointer {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        let rc = try SQLiteOpen.sqliteOpenV2(url.path, &handle, flags, nil)
        try #require(rc == SQLITE_OK, "raw fixture open failed with \(rc)")
        return try #require(handle, "raw fixture open returned no handle")
    }

    /// Turns DQS off on a raw handle, as every production open does.
    static func disableDQS(_ handle: OpaquePointer) throws {
        try #require(persistencekit_sqlite_disable_dqs(handle) == SQLITE_OK, "turning DQS off failed")
    }

    /// The DQS settings of a handle: 1 when a setting is on, 0 when it is off.
    static func dqsState(_ handle: OpaquePointer) throws -> (dml: Int32, ddl: Int32) {
        var dml: Int32 = -1
        var ddl: Int32 = -1
        // The inout call sits outside #require so the macro never captures &dml or &ddl.
        let rc = persistencekit_sqlite_read_dqs(handle, &dml, &ddl)
        try #require(rc == SQLITE_OK, "reading the DQS state failed")
        return (dml, ddl)
    }

    /// Runs one fixture statement on a raw handle and fails the test if SQLite refuses it.
    static func rawExec(_ handle: OpaquePointer, _ sql: String) throws {
        let rc = sqlite3_exec(handle, sql, nil, nil, nil)
        try #require(rc == SQLITE_OK,
                     "fixture statement failed: \(String(cString: sqlite3_errmsg(handle))) in \(sql)")
    }
}
