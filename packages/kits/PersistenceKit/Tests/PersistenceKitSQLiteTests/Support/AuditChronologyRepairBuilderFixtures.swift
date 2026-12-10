// AuditChronologyRepairBuilderFixtures.swift
// AuditChronologyRepairTests setup: fixture estate builders.

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
import PersistenceKitTestSupport
import PersistenceKitSQLiteConfig
@testable import PersistenceKitSQLite
import SQLCipher

extension AuditChronologyRepairTests {

    // MARK: - Fixture builders

    /// Copies the historical bad shape: both indexes hold literal-name entries for
    /// the three early rows; the two later rows have their true split tuples.
    /// The fixed row roles match HIST_SWIFT in historical_flat_fixtures.sql.
    static func buildHistoricalEstate(at url: URL) throws -> HistoricalRows {
        try copyHistoricalFixture("hist_swift", to: url)
        return HistoricalRows(
            zeroPacked: try #require(UUID(uuidString: "00000001-0000-4000-8000-000000000001")),
            physicalZero: try #require(UUID(uuidString: "00000001-0000-4000-8000-000000000004")),
            missedSecond: try #require(UUID(uuidString: "00000001-0000-4000-8000-000000000003")),
            missedFirst: try #require(UUID(uuidString: "00000001-0000-4000-8000-000000000002")),
            fullWidth: try #require(UUID(uuidString: "00000001-0000-4000-8000-000000000005")))
    }

    /// The NULL-component fixture. The columns are nullable and start NULL, and the
    /// indexes are created after the rows exist, so their entries include the NULLs and
    /// agree with the table. DQS is off throughout.
    static func buildNullEstate(at url: URL, nullCase: NullCase) throws -> NullRows {
        let rows = NullRows(target: UUID(), zeroPacked: UUID(), physicalZero: UUID(), fullWidth: UUID())
        let handle = try openRawFixture(url)
        defer { sqlite3_close(handle) }
        try disableDQS(handle)
        try rawExec(handle, legacyAuditDDL(hlcNotNull: true))
        try addChronoColumns(handle, tail: "")
        try rawExec(handle, auditInsertSQL(row: rows.zeroPacked, packed: 0, split: [0, 0, 0]))
        try rawExec(handle, auditInsertSQL(row: rows.physicalZero, packed: packedPhysicalZero, split: [0, 2, 1]))
        try rawExec(handle, auditInsertSQL(row: rows.fullWidth, packed: packedFullWidth,
                                           split: [1_700_000_000_000_000, 7, 3]))
        try rawExec(handle, auditInsertSQL(row: rows.target, packed: nullCase.packed, split: nullCase.split))
        try rawExec(handle, rowChronoDDL)
        try rawExec(handle, chronoDDL)
        return rows
    }

    /// The refusal fixture. The chronological index is stale, so a repair that wrongly
    /// proceeds would visibly change it. One row carries a NULL packed value.
    static func buildRefusalEstate(at url: URL, shape: RefusalShape) throws {
        try copyHistoricalFixture("sentinel_zero", to: url)
        let handle = try openRawFixture(url)
        defer { sqlite3_close(handle) }
        try rawExec(handle, auditInsertSQL(row: UUID(), packed: nil, split: shape.split))
    }

    /// The S-97 non-INTEGER fixture. The chronological indexes are stale: the sentinel row is
    /// written before the columns exist, so its index entries hold the literal names. The
    /// sentinel is eligible, with a nonzero packed value and the zero default in its split
    /// columns. The damaged row is written after the columns, with a complete nonzero split
    /// tuple and the packed value of the storage class under test.
    static func buildNonIntegerPackedEstate(at url: URL, packedLiteral: String) throws -> NonIntegerRows {
        try copyHistoricalFixture("sentinel", to: url)
        let rows = NonIntegerRows(
            sentinel: try #require(UUID(uuidString: "00000003-0000-4000-8000-000000000001")),
            damaged: UUID())
        let handle = try openRawFixture(url)
        defer { sqlite3_close(handle) }
        try rawExec(handle, auditInsertSQL(row: rows.damaged, packedLiteral: packedLiteral, split: [5, 5, 5]))
        return rows
    }

    /// The S-97 view fixture. The real audit table carries every required column under
    /// another name, and `_storagekit_audit` is a view over it. The real table holds an
    /// eligible sentinel row, so a repair that proceeded would have a row to write.
    static func buildAuditViewEstate(at url: URL) throws {
        let handle = try openRawFixture(url)
        defer { sqlite3_close(handle) }
        try disableDQS(handle)
        try rawExec(handle, legacyAuditDDL(hlcNotNull: true))
        try addChronoColumns(handle, tail: " NOT NULL DEFAULT 0")
        try rawExec(handle, auditInsertSQL(row: UUID(), packed: packedFirst))
        try rawExec(handle, #"ALTER TABLE "_storagekit_audit" RENAME TO "_storagekit_audit_real""#)
        try rawExec(handle, #"CREATE VIEW "_storagekit_audit" AS SELECT * FROM "_storagekit_audit_real""#)
    }

    /// The single-stale-index fixture. The stale index is built while the columns do not
    /// exist and is given two rows with packed zero, which are intact. The other index is
    /// built after the columns, from the table.
    static func buildSingleStaleIndexEstate(at url: URL, stale: StaleIndex) throws {
        let variant: String
        switch stale {
        case .rowChrono: variant = "stale_row"
        case .chrono: variant = "stale_chrono"
        }
        try copyHistoricalFixture(variant, to: url)
    }

    /// Healthy rows under the modern shape. The row index is built after the columns. The
    /// chronological index is built if `chronoIndexDDL` is given and left out if it is nil.
    static func buildHealthyRowsEstate(at url: URL, chronoIndexDDL: String?) throws {
        let handle = try openRawFixture(url)
        defer { sqlite3_close(handle) }
        try disableDQS(handle)
        try rawExec(handle, legacyAuditDDL(hlcNotNull: true))
        try addChronoColumns(handle, tail: " NOT NULL DEFAULT 0")
        try rawExec(handle, rowChronoDDL)
        if let chronoIndexDDL {
            try rawExec(handle, chronoIndexDDL)
        }
        try rawExec(handle, auditInsertSQL(row: UUID(), packed: 0, split: [0, 0, 0]))
        try rawExec(handle, auditInsertSQL(row: UUID(), packed: packedFullWidth,
                                           split: [1_700_000_000_000_000, 7, 3]))
    }

    /// The row-only fixture. Both indexes are built after the columns, so they agree with
    /// the rows. One row carries a nonzero packed value and the zero default in its split
    /// columns, which is damage that the indexes cannot see. Returns that row.
    static func buildRowOnlyDamageEstate(at url: URL) throws -> UUID {
        let damaged = UUID()
        let handle = try openRawFixture(url)
        defer { sqlite3_close(handle) }
        try disableDQS(handle)
        try rawExec(handle, legacyAuditDDL(hlcNotNull: true))
        try addChronoColumns(handle, tail: " NOT NULL DEFAULT 0")
        try rawExec(handle, rowChronoDDL)
        try rawExec(handle, chronoDDL)
        // Written without the split columns, so they take the zero default while the packed value is nonzero.
        try rawExec(handle, auditInsertSQL(row: damaged, packed: packedFirst))
        try rawExec(handle, auditInsertSQL(row: UUID(), packed: 0, split: [0, 0, 0]))
        return damaged
    }
}
