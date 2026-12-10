// RepairVector.swift
//
// Hand-derived HLC wire vectors for the CKSideSchema HLC repair tests
// (CKSideSchemaHLCRepairTests.swift).

import Testing
import Foundation
import CloudKit
import SubstrateTypes
import PersistenceKit
import PersistenceKitInMemory
import ConvergenceKit
@testable import ConvergenceKitCloudKit
@testable import ConvergenceKitCloudKitTestSupport

// MARK: - CKSideSchema HLC repair

/// Expected `sync_hlc_wire` bytes, worked by hand from the canonical 16-byte wire layout
/// (little-endian physical Int64, then logical UInt32, then node UInt32) and from the legacy
/// packing layout. They do not come from LegacyPackedHLCMigration, so the helper cannot
/// stand in as its own oracle.
enum RepairVector {
    /// Packed 0 is the never-written sentinel. It reconstructs to HLC.zero, which is 16 zero bytes.
    static let wireZero: [UInt8] = Array(repeating: 0, count: 16)

    /// Packed 0x0F12_3412_3456_789A: node 15 in bits 56-63, logical 0x1234 in bits 40-55,
    /// and low40 0x12_3456_789A. Band-1 physical is (1 << 40) | low40 = 0x0000_0112_3456_789A.
    static let packedNodeFifteen: Int64 = 0x0F12_3412_3456_789A
    static let wireNodeFifteen: [UInt8] = [
        0x9A, 0x78, 0x56, 0x34, 0x12, 0x01, 0x00, 0x00,  // physical 0x0000_0112_3456_789A, LE
        0x34, 0x12, 0x00, 0x00,                          // logical 0x1234, LE
        0x0F, 0x00, 0x00, 0x00,                          // node 15, LE
    ]

    /// Packed 0x0300_0200_0000_0042: node 3, logical 0x0002, low40 0x42. Band-1 physical is
    /// (1 << 40) | 0x42 = 0x0000_0100_0000_0042.
    static let packedNodeThree: Int64 = 0x0300_0200_0000_0042
    static let wireNodeThree: [UInt8] = [
        0x42, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00,  // physical 0x0000_0100_0000_0042, LE
        0x02, 0x00, 0x00, 0x00,                          // logical 2, LE
        0x03, 0x00, 0x00, 0x00,                          // node 3, LE
    ]

    /// A valid wire already present on a row. physical 7777 (0x1E61), logical 3, node 4.
    /// The repair must leave it alone even when the row's packed value reconstructs differently.
    static let wireExisting: [UInt8] = [
        0x61, 0x1E, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x03, 0x00, 0x00, 0x00,
        0x04, 0x00, 0x00, 0x00,
    ]
}
