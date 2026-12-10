// AuditChronologyRepairSQLFixtures.swift
// AuditChronologyRepairTests setup: fixture SQL.

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
import PersistenceKitTestSupport
import PersistenceKitSQLiteConfig
@testable import PersistenceKitSQLite
import SQLCipher

extension AuditChronologyRepairTests {

    // MARK: - Fixture SQL

    /// The audit table before the chronological columns existed. `hlcNotNull` false gives
    /// the legacy shape that allows a NULL packed value.
    static func legacyAuditDDL(hlcNotNull: Bool) -> String {
        let hlcConstraint = hlcNotNull ? " NOT NULL" : ""
        return #"""
            CREATE TABLE "_storagekit_audit" (
              "event_id" TEXT NOT NULL,
              "hlc" INTEGER\#(hlcConstraint),
              "estate_uuid" TEXT NOT NULL,
              "row_id" TEXT NOT NULL,
              "verb" TEXT NOT NULL,
              "before_adj" INTEGER,
              "before_op" INTEGER,
              "before_pv" INTEGER,
              "after_adj" INTEGER NOT NULL,
              "after_op" INTEGER NOT NULL,
              "after_pv" INTEGER NOT NULL,
              "before_udc" INTEGER,
              "before_qid" INTEGER,
              "after_udc" INTEGER NOT NULL,
              "after_qid" INTEGER NOT NULL,
              "actor" TEXT NOT NULL,
              "reason" TEXT,
              PRIMARY KEY ("event_id", "hlc")
            )
            """#
    }

    /// One audit row as an INSERT. A nil `packed` binds SQL NULL to the packed `hlc`
    /// column, and a value binds as an INTEGER. See the `packedLiteral` overload for the
    /// other storage classes.
    static func auditInsertSQL(row: UUID, packed: Int64?, split: [Int64?]? = nil) -> String {
        auditInsertSQL(row: row, packedLiteral: packed.map { "\($0)" } ?? "NULL", split: split)
    }

    /// One audit row as an INSERT, with `packedLiteral` as the SQL text bound to the packed
    /// `hlc` column, so a fixture can store a TEXT, REAL or BLOB value. A nil `split` leaves
    /// the three chronological columns out of the statement, the way rows written before
    /// those columns existed look. Otherwise each element is bound, with nil as SQL NULL.
    /// The event ID is fresh, so the primary key never collides.
    static func auditInsertSQL(row: UUID, packedLiteral: String, split: [Int64?]? = nil) -> String {
        var columns = #""event_id", "hlc", "estate_uuid", "row_id", "verb", "after_adj", "after_op", "after_pv", "after_udc", "after_qid", "actor""#
        var values = "'\(UUID().uuidString)', \(packedLiteral), '\(estateText)', '\(row.uuidString)', 'insert', 0, 0, 0, 0, 0, 'tester'"
        if let split {
            columns += #", "physical_time", "logical_count", "node_id""#
            let parts = split.map { value in value.map { "\($0)" } ?? "NULL" }
            values += ", " + parts.joined(separator: ", ")
        }
        return #"INSERT INTO "_storagekit_audit" (\#(columns)) VALUES (\#(values));"#
    }

    /// Adds the three chronological columns the way the shipped open does. `tail` gives the
    /// constraint: " NOT NULL DEFAULT 0" for the modern shape, " DEFAULT 0" for a nullable
    /// column that starts at zero, and "" for a nullable column that starts NULL.
    static func addChronoColumns(_ handle: OpaquePointer, tail: String) throws {
        for column in ["physical_time", "logical_count", "node_id"] {
            try rawExec(handle, #"ALTER TABLE "_storagekit_audit" ADD COLUMN "\#(column)" INTEGER\#(tail)"#)
        }
    }

    static func indexCountSQL(_ name: String) -> String {
        "SELECT COUNT(*) FROM sqlite_master WHERE type = 'index' AND name = '\(name)'"
    }

    static func configuration(_ url: URL) -> EstateConfiguration {
        EstateConfiguration(estateID: UUID(), backend: .sqlite(url: url, busyTimeout: 5.0))
    }
}
