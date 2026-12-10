// AuditChronologyRepairRowFixtures.swift
// AuditChronologyRepairTests setup: the fixture row roles and the write probe.

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
import PersistenceKitTestSupport
import PersistenceKitSQLiteConfig
@testable import PersistenceKitSQLite
import SQLCipher

extension AuditChronologyRepairTests {

    /// The rows of the historical fixture, by role.
    struct HistoricalRows: Sendable {
        /// Packed zero, written before the columns: intact at (0, 0, 0), with literal index entries.
        let zeroPacked: UUID
        /// Physical zero, logical 2, node 1, written after the columns: intact.
        let physicalZero: UUID
        /// Packed (42, 1, 2), written before the columns: a missed zero sentinel.
        let missedSecond: UUID
        /// Packed (10^12, 3, 7), written before the columns: a missed zero sentinel.
        let missedFirst: UUID
        /// Full-width physical time, written after the columns: intact.
        let fullWidth: UUID
    }

    /// The rows of the NULL-component fixture. `target` is the row the case damages.
    struct NullRows: Sendable {
        let target: UUID
        let zeroPacked: UUID
        let physicalZero: UUID
        let fullWidth: UUID
    }

    /// The rows of the non-INTEGER fixture. `sentinel` is the eligible zero-sentinel row and
    /// `damaged` holds the non-INTEGER packed value.
    struct NonIntegerRows: Sendable {
        let sentinel: UUID
        let damaged: UUID
    }

    /// A probe of the repair connection and of a second connection, taken before and after
    /// a call. Equal probes mean the call wrote no row, committed nothing and changed no
    /// schema object.
    struct WriteProbe: Equatable, Sendable, CustomStringConvertible {
        let totalChanges: Int64
        let dataVersion: Int64
        let schemaVersion: Int64

        var description: String {
            "total_changes=\(totalChanges) data_version=\(dataVersion) schema_version=\(schemaVersion)"
        }
    }
}
