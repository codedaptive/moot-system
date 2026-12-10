// HLC+Packed.swift
//
// HLC packed accessor.

import Foundation
import PersistenceKit
import SubstrateTypes

extension HLC {
    var packed: UInt64 {
        let p = UInt64(bitPattern: Int64(physicalTime)) & 0xFFFF_FFFF_FFFF
        let l = UInt64(UInt32(bitPattern: logicalCount) & 0xFFF)
        let n = UInt64(UInt32(bitPattern: nodeID) & 0xF)
        return (p << 16) | (l << 4) | n
    }
}
