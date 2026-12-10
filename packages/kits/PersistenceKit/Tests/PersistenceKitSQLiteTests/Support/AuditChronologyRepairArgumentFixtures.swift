// AuditChronologyRepairArgumentFixtures.swift
// AuditChronologyRepairTests setup: the argument types of the parameterized tests.

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
import PersistenceKitTestSupport
import PersistenceKitSQLiteConfig
@testable import PersistenceKitSQLite
import SQLCipher

extension AuditChronologyRepairTests {

    // MARK: - Argument types

    /// One NULL-component case. `split` holds the stored physical_time, logical_count and
    /// node_id, with nil as the SQL NULL under test and 9 as the components that survive
    /// the NULL and must still be overwritten. `expected` is the tuple the shipped packed
    /// decoder yields for `packed`.
    struct NullCase: Sendable, CustomTestStringConvertible {
        let name: String
        let split: [Int64?]
        let packed: Int64
        let expected: HLC

        var testDescription: String { name }
    }

    /// One non-INTEGER packed value, S-97. `packedLiteral` is the SQL literal the fixture
    /// binds, so the stored value keeps the storage class under test. `storedText` is the
    /// SQLite `quote()` of that value, which is the text the refusal reports.
    struct NonIntegerPackedCase: Sendable, CustomTestStringConvertible {
        let name: String
        let packedLiteral: String
        let storedText: String

        var testDescription: String { name }
    }

    /// The two refusal shapes: a NULL packed value beside a complete split tuple, and a
    /// NULL packed value beside an all-NULL split tuple. Both must refuse.
    enum RefusalShape: Sendable, CaseIterable, CustomTestStringConvertible {
        case completeTuple
        case nullTuple

        var split: [Int64?] {
            switch self {
            case .completeTuple: return [5, 5, 5]
            case .nullTuple: return [nil, nil, nil]
            }
        }

        var testDescription: String {
            switch self {
            case .completeTuple: return "NULL packed hlc, complete split tuple"
            case .nullTuple: return "NULL packed hlc, NULL split tuple"
            }
        }
    }

    /// Which chronological index is stale. The stale one is built while the HLC columns
    /// do not exist, so its early entries hold literal names. The other is built after
    /// the columns exist, so it agrees with the rows.
    enum StaleIndex: Sendable, CaseIterable, CustomTestStringConvertible {
        case chrono
        case rowChrono

        var name: String {
            switch self {
            case .chrono: return AuditChronologyRepairTests.chronoIndexName
            case .rowChrono: return AuditChronologyRepairTests.rowChronoIndexName
            }
        }

        var other: StaleIndex {
            switch self {
            case .chrono: return .rowChrono
            case .rowChrono: return .chrono
            }
        }

        var testDescription: String { name }
    }
}
