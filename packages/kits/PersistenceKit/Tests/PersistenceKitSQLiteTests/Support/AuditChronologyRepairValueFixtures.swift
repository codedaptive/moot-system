// AuditChronologyRepairValueFixtures.swift
// AuditChronologyRepairTests setup: fixture values.

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
import PersistenceKitTestSupport
import PersistenceKitSQLiteConfig
@testable import PersistenceKitSQLite
import SQLCipher

extension AuditChronologyRepairTests {

    // MARK: - Fixture values

    /// The `estate_uuid` used by the SQL insertion helpers, not the checked-in historical fixtures.
    /// Uppercase hex, valid as a UUID so the shipped decoder accepts it.
    static let estateText = "00000000-0000-0000-0000-00000000E57A"

    /// The caller-supplied instant for tests without a dedicated `now` vector. It formats to
    /// 2023-11-14T22:13:20.123Z, the positive timestamp vector.
    static let fixedRepairNow = ISO8601.date(epochMilliseconds: 1_700_000_000_123)

    static let chronoIndexName = "_storagekit_audit_chrono"
    static let rowChronoIndexName = "_storagekit_audit_row_chrono"
    /// The two chronological indexes in the lexical order the repair reports them.
    static let chronoIndexNames = ["_storagekit_audit_chrono", "_storagekit_audit_row_chrono"]

    /// The shipped index definitions, copied from the open path's DDL.
    static let rowChronoDDL = #"CREATE INDEX "_storagekit_audit_row_chrono" ON "_storagekit_audit" ("row_id", "physical_time", "logical_count", "node_id")"#
    static let chronoDDL = #"CREATE INDEX "_storagekit_audit_chrono" ON "_storagekit_audit" ("physical_time", "logical_count", "node_id")"#
    /// Named like the chronological index but covering only two of its columns.
    static let wrongCoverageChronoDDL = #"CREATE INDEX "_storagekit_audit_chrono" ON "_storagekit_audit" ("physical_time", "logical_count")"#

    /// Packed `hlc` values. Each comment gives the tuple the shipped packed decoder yields.
    /// Physical time is kept to 40 bits in the packed value, logical count to 16 bits at
    /// bit 40, and the node to the top byte at bit 56.
    static let packedFirst: Int64 = 1_000_000_000_000 | (3 << 40) | (7 << 56)
    /// Physical zero with logical 2 and node 1. A legitimate tuple, not a sentinel.
    static let packedPhysicalZero: Int64 = (2 << 40) | (1 << 56)
    /// Physical 1_700_000_000_000_000 truncated to the 40 packed bits, the way HLC.packed
    /// keeps it. The full-width value lives only in the split columns.
    static let packedFullWidth: Int64 = (1_700_000_000_000_000 & 0xFF_FFFF_FFFF) | (7 << 40) | (3 << 56)
    /// Node byte 0xC8 (200) decodes to node -56 under the shipped sign extension.
    static let packedNegativeNode: Int64 = 1000 | (2 << 40) | Int64(bitPattern: UInt64(200) << 56)

    /// The chronological order of the historical fixture after repair.
    static let historicalChronology: [HLC] = [
        HLC(physicalTime: 0, logicalCount: 0, nodeID: 0),
        HLC(physicalTime: 0, logicalCount: 2, nodeID: 1),
        HLC(physicalTime: 42, logicalCount: 1, nodeID: 2),
        HLC(physicalTime: 1_000_000_000_000, logicalCount: 3, nodeID: 7),
        HLC(physicalTime: 1_700_000_000_000_000, logicalCount: 7, nodeID: 3),
    ]

    /// The packed `hlc` of the pk-reserve12 rows under the shipped packing: (1_000_000_000_000, 3, 7)
    /// and (42, 1, 2). The fixture stores these packed values with the split columns absent.
    static let reserve12PackedRow1: Int64 = (7 << 56) | (3 << 40) | 1_000_000_000_000
    static let reserve12PackedRow2: Int64 = (2 << 56) | (1 << 40) | 42

    /// Every audit row of the pk-reserve12 fixture as one line, in event order: the event, estate and
    /// row identities, verb, actor, the reason and before-bitmap columns (all NULL), the after-bitmap
    /// columns (all 0), then the packed `hlc` with its storage class.
    static let reserve12ContentSQL = """
        SELECT "event_id" || '|' || "estate_uuid" || '|' || "row_id" || '|' || "verb" || '|' || "actor" || '|' || quote("reason") || '|' || quote("before_adj") || '|' || quote("before_op") || '|' || quote("before_pv") || '|' || quote("before_udc") || '|' || quote("before_qid") || '|' || "after_adj" || '|' || "after_op" || '|' || "after_pv" || '|' || "after_udc" || '|' || "after_qid" || '|' || typeof("hlc") || ':' || CAST("hlc" AS TEXT) FROM "_storagekit_audit" NOT INDEXED ORDER BY "event_id"
        """

    /// The `reserve12ContentSQL` lines the checked-in fixture must hold before and after repair.
    static let reserve12Content: [String] = [
        "0000000A-0000-4000-9000-00000000E001|0000000A-0000-4000-A000-000000000001|0000000A-0000-4000-8000-000000000001|insert|reserve12-fixture|NULL|NULL|NULL|NULL|NULL|NULL|0|0|0|0|0|integer:\(AuditChronologyRepairTests.reserve12PackedRow1)",
        "0000000A-0000-4000-9000-00000000E002|0000000A-0000-4000-A000-000000000001|0000000A-0000-4000-8000-000000000002|insert|reserve12-fixture|NULL|NULL|NULL|NULL|NULL|NULL|0|0|0|0|0|integer:\(AuditChronologyRepairTests.reserve12PackedRow2)",
    ]

    /// The NULL-component matrix. Each case damages one chronological component with a real
    /// SQL NULL, with the packed value either nonzero or zero, plus one case whose packed
    /// node byte is negative after sign extension.
    static let nullCases: [NullCase] = [
        NullCase(name: "physical_time NULL, packed nonzero", split: [nil, 9, 9],
                 packed: AuditChronologyRepairTests.packedFirst,
                 expected: HLC(physicalTime: 1_000_000_000_000, logicalCount: 3, nodeID: 7)),
        NullCase(name: "logical_count NULL, packed nonzero", split: [9, nil, 9],
                 packed: AuditChronologyRepairTests.packedFirst,
                 expected: HLC(physicalTime: 1_000_000_000_000, logicalCount: 3, nodeID: 7)),
        NullCase(name: "node_id NULL, packed nonzero", split: [9, 9, nil],
                 packed: AuditChronologyRepairTests.packedFirst,
                 expected: HLC(physicalTime: 1_000_000_000_000, logicalCount: 3, nodeID: 7)),
        NullCase(name: "physical_time NULL, packed zero", split: [nil, 9, 9], packed: 0,
                 expected: HLC(physicalTime: 0, logicalCount: 0, nodeID: 0)),
        NullCase(name: "logical_count NULL, packed zero", split: [9, nil, 9], packed: 0,
                 expected: HLC(physicalTime: 0, logicalCount: 0, nodeID: 0)),
        NullCase(name: "node_id NULL, packed zero", split: [9, 9, nil], packed: 0,
                 expected: HLC(physicalTime: 0, logicalCount: 0, nodeID: 0)),
        NullCase(name: "physical_time NULL, packed node byte 200", split: [nil, 9, 9],
                 packed: AuditChronologyRepairTests.packedNegativeNode,
                 expected: HLC(physicalTime: 1000, logicalCount: 2, nodeID: -56)),
    ]

    /// The S-97 non-INTEGER packed values. Each literal keeps its storage class under INTEGER
    /// affinity: text that is not a number stays TEXT, 0.5 is not lossless so it stays REAL
    /// (a whole value such as 5.0 would be stored as INTEGER), and X'01' stays BLOB.
    static let nonIntegerPackedCases: [NonIntegerPackedCase] = [
        NonIntegerPackedCase(name: "TEXT packed hlc", packedLiteral: "'abc'", storedText: "'abc'"),
        // SQLite preserves invalid UTF-8 in TEXT; the quoted diagnostic decodes it lossily.
        NonIntegerPackedCase(name: "invalid UTF-8 TEXT packed hlc", packedLiteral: "CAST(X'FF' AS TEXT)", storedText: "'\u{FFFD}'"),
        NonIntegerPackedCase(name: "REAL packed hlc", packedLiteral: "0.5", storedText: "0.5"),
        NonIntegerPackedCase(name: "BLOB packed hlc", packedLiteral: "X'01'", storedText: "X'01'"),
    ]
}
