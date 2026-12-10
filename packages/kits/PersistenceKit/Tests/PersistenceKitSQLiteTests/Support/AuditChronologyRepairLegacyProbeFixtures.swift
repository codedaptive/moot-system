// AuditChronologyRepairLegacyProbeFixtures.swift
// AuditChronologyRepairTests setup: legacy-layout reads and probes.

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
import PersistenceKitTestSupport
import PersistenceKitSQLiteConfig
@testable import PersistenceKitSQLite
import SQLCipher

extension AuditChronologyRepairTests {

    // MARK: - Legacy-layout reads and probes

    /// The column names of the audit table, in table order.
    static func auditColumns(_ connection: SQLiteConnection) throws -> [String] {
        try textRows(connection, "SELECT name FROM pragma_table_info('_storagekit_audit')")
    }

    /// The names of every index on the audit table, in name order.
    static func auditIndexNames(_ connection: SQLiteConnection) throws -> [String] {
        try textRows(connection,
                     "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = '_storagekit_audit' ORDER BY name")
    }

    /// Every audit row's rowid, event, packed value and row identity, read without the indexes.
    static let auditRowsSQL = #"SELECT rowid || '|' || quote("event_id") || '|' || quote("hlc") || '|' || quote("row_id") FROM "_storagekit_audit" NOT INDEXED ORDER BY rowid"#

    /// Each ledger row as `kit=storage class:value`, in kit order. `typeof` distinguishes
    /// INTEGER from TEXT; CAST supplies the value's text representation.
    static func ledgerLines(_ connection: SQLiteConnection) throws -> [String] {
        try textRows(connection, #"SELECT "kit_id" || '=' || typeof("applied_at") || ':' || CAST("applied_at" AS TEXT) FROM "_storagekit_migrations" ORDER BY "kit_id""#)
    }

    /// The `storage class:value` of one ledger row's `applied_at`, or "missing".
    static func ledgerValue(_ connection: SQLiteConnection, _ kit: String) throws -> String {
        try textRows(connection, "SELECT typeof(\"applied_at\") || ':' || CAST(\"applied_at\" AS TEXT) FROM \"_storagekit_migrations\" WHERE \"kit_id\" = '\(kit)'").first ?? "missing"
    }

    /// Every schema object as its type, name, table and DDL text, in name order. Comparing
    /// this before and after a call shows whether any table, index or trigger changed.
    static func schemaObjects(_ connection: SQLiteConnection) throws -> [String] {
        try textRows(connection, "SELECT type || ':' || name || ':' || IFNULL(tbl_name, '') || ':' || IFNULL(sql, '') FROM sqlite_master ORDER BY name, type")
    }

    /// The outcome of one `repairAuditChronology(now:)` call at `now`, returned rather than thrown
    /// so that a refusal shows up as an assertion failure.
    static func repairOutcome(_ storage: SQLiteStorage, now: Date) async -> Result<AuditChronologyRepairReport, any Error> {
        do {
            return .success(try await storage.repairAuditChronology(now: now))
        } catch {
            return .failure(error)
        }
    }

    /// The bytes of the estate file and its WAL. A missing file reads as nil.
    static func fileBytes(_ url: URL) -> [Data?] {
        [url.path, url.path + "-wal"].map { FileManager.default.contents(atPath: $0) }
    }
}
