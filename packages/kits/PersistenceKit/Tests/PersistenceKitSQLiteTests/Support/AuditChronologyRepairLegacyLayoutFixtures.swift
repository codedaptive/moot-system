// AuditChronologyRepairLegacyLayoutFixtures.swift
// AuditChronologyRepairTests setup: legacy-layout argument types.

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
import PersistenceKitTestSupport
import PersistenceKitSQLiteConfig
@testable import PersistenceKitSQLite
import SQLCipher

extension AuditChronologyRepairTests {

    // MARK: - Legacy-layout argument types

    /// Which chronological split columns a legacy estate lacks. `missing` lists the absent
    /// columns, and the empty list is the complete, modern layout.
    struct SplitLayout: Sendable, CustomTestStringConvertible {
        let missing: [String]

        var testDescription: String {
            missing.isEmpty ? "complete split layout" : "missing \(missing.joined(separator: ", "))"
        }

        /// The split columns the table holds.
        var present: [String] {
            AuditChronologyRepairTests.splitColumnNames.filter { !missing.contains($0) }
        }

        /// The seven nonempty subsets of the split columns, then the complete layout.
        static let all: [SplitLayout] = [
            SplitLayout(missing: ["physical_time"]),
            SplitLayout(missing: ["logical_count"]),
            SplitLayout(missing: ["node_id"]),
            SplitLayout(missing: ["physical_time", "logical_count"]),
            SplitLayout(missing: ["physical_time", "node_id"]),
            SplitLayout(missing: ["logical_count", "node_id"]),
            SplitLayout(missing: ["physical_time", "logical_count", "node_id"]),
            SplitLayout(missing: []),
        ]
    }

    /// One audit row of a legacy-layout fixture. `split` holds only the chronological columns the table
    /// has, and `expected` is the tuple the repair must leave for the row.
    struct PushRow: Sendable {
        let id: UUID
        let packedLiteral: String
        let split: [String: Int64]
        let expected: [Int64]
    }

    /// One migration ledger row. `appliedLiteral` is the SQL literal, so an INTEGER and a TEXT
    /// stamp keep their storage class.
    struct LedgerEntry: Sendable {
        let kitID: String
        let appliedLiteral: String
    }

    /// A packed-column index that a legacy estate may carry, with the columns it covers.
    struct PackedIndex: Sendable {
        let name: String
        let columns: [String]
        let ddl: String
    }

    /// Which packed-column indexes an otherwise complete legacy estate carries, and whether
    /// the reason column is missing.
    struct PushIndexCase: Sendable, CustomTestStringConvertible {
        let name: String
        let hasReason: Bool
        let packedIndexes: [String]

        var testDescription: String { name }

        static let all: [PushIndexCase] = [
            PushIndexCase(name: "reason column alone", hasReason: false, packedIndexes: []),
            PushIndexCase(name: "row_hlc packed index alone", hasReason: true,
                          packedIndexes: ["_storagekit_audit_row_hlc"]),
            PushIndexCase(name: "hlc packed index alone", hasReason: true,
                          packedIndexes: ["_storagekit_audit_hlc"]),
        ]
    }

    /// The two estate shapes for the no-op gate: a legacy estate repaired once before the
    /// check, and a healthy estate written by the ordinary open path.
    enum PushEstateKind: Sendable, CaseIterable, CustomTestStringConvertible {
        case legacy
        case healthy

        var testDescription: String {
            switch self {
            case .legacy: return "legacy estate, second repair"
            case .healthy: return "healthy estate, ordinary open"
            }
        }
    }
}
