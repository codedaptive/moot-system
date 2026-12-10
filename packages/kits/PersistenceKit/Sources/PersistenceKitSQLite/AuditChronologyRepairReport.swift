// AuditChronologyRepairReport.swift
//
// The changes an explicit audit chronology repair applied.

import Foundation
import PersistenceKit

/// Changes applied by an explicit audit chronology repair.
public struct AuditChronologyRepairReport: Sendable, Equatable {
    /// Number of HLC tuples restored from packed HLC, including every row when a split column was missing.
    public let rowsRepaired: Int64
    /// Names of indexes actually rebuilt, in lexical order.
    public let rebuiltIndexes: [String]
}
