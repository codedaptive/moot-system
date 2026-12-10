// AuditChronologyRepairLegacyValueFixtures.swift
// AuditChronologyRepairTests setup: legacy-layout fixture values.

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
import PersistenceKitTestSupport
import PersistenceKitSQLiteConfig
@testable import PersistenceKitSQLite
import SQLCipher

extension AuditChronologyRepairTests {

    // MARK: - Legacy-layout fixture values

    static let splitColumnNames = ["physical_time", "logical_count", "node_id"]
    /// The packed-column indexes the explicit repair drops. Both key on `hlc`, which
    /// the current chronological key does not order by.
    static let packedIndexNames = ["_storagekit_audit_row_hlc", "_storagekit_audit_hlc"]
    static let packedIndexDefinitions: [PackedIndex] = [
        PackedIndex(name: "_storagekit_audit_row_hlc", columns: ["row_id", "hlc"],
                    ddl: #"CREATE INDEX "_storagekit_audit_row_hlc" ON "_storagekit_audit" ("row_id", "hlc")"#),
        PackedIndex(name: "_storagekit_audit_hlc", columns: ["hlc"],
                    ddl: #"CREATE INDEX "_storagekit_audit_hlc" ON "_storagekit_audit" ("hlc")"#),
    ]

    /// Packed values at the decoder's boundaries: a full 40-bit physical time, a full 16-bit
    /// logical count, and a node byte of 0x80, which decodes to -128.
    static let packedExact40: Int64 = (1 << 40) - 1
    static let packedExact16: Int64 = (65_535 << 40) | 1
    static let packedSigned8: Int64 = Int64(bitPattern: UInt64(0x80) << 56) | 5

    /// Only the integer-0 sentinel, for the refusal and rollback gates.
    static let integerZeroLedger: [LedgerEntry] = [
        LedgerEntry(kitID: "zero_integer", appliedLiteral: "0"),
    ]

    /// The S-271 timestamp rule: both sentinels, positive and negative epoch-ms, and text that
    /// is not a sentinel.
    static let timestampLedger: [LedgerEntry] = [
        LedgerEntry(kitID: "zero_integer", appliedLiteral: "0"),
        LedgerEntry(kitID: "epoch_text", appliedLiteral: "'1970-01-01T00:00:00.000Z'"),
        LedgerEntry(kitID: "positive_ms", appliedLiteral: "1700000000123"),
        LedgerEntry(kitID: "negative_ms", appliedLiteral: "-1"),
        LedgerEntry(kitID: "negative_1001_ms", appliedLiteral: "-1001"),
        LedgerEntry(kitID: "text_kept", appliedLiteral: "'2026-01-01T00:00:00.000Z'"),
    ]

    /// Packed `hlc` values the explicit repair must refuse before any legacy step: NULL and the
    /// three non-INTEGER storage classes.
    static let badPackedCases: [NonIntegerPackedCase] = [
        NonIntegerPackedCase(name: "NULL packed hlc", packedLiteral: "NULL", storedText: "NULL"),
        NonIntegerPackedCase(name: "TEXT packed hlc", packedLiteral: "'abc'", storedText: "'abc'"),
        NonIntegerPackedCase(name: "REAL packed hlc", packedLiteral: "0.5", storedText: "0.5"),
        NonIntegerPackedCase(name: "BLOB packed hlc", packedLiteral: "X'01'", storedText: "X'01'"),
    ]
}
