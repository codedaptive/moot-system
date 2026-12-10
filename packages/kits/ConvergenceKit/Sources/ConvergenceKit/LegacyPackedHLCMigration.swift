// LegacyPackedHLCMigration.swift
//
// One-time migration helper: rebuilds a full-width HLC from a legacy 40-bit
// `HLC.packed` value. The explicit upgrade repair
// `CKSideSchema.backfillSyncHLCWireIfNeeded(storage:)` in CKSideSchema+Ensure.swift uses it
// to backfill `_ck_sync_meta.sync_hlc_wire` from `sync_hlc`. Nothing else calls it:
// `CKSideSchema.ensure(storage:)` and the enable path do not run the repair. It is
// the inverse of the packing in HLC.swift (`packed` and `init(packed:)`).
//
// SCOPE: `_ck_sync_meta` is the only carrier that needs this. The other
// full-width carriers (_ck_sync_meta_cols, _fed_sync_meta, _fed_sync_meta_cols,
// _ck_outbox, _fed_outbox) were added after v1.0.33 and hold no shipped rows, so
// they widen by additive schema bump with nothing to recover. `_ck_sync_meta`
// alone carries truncated production data from shipped devices.
//
// RECOVERABILITY (checked against the packing code):
//
//   packed = (nodeID_low8 << 56) | (logicalCount_low16 << 40)
//            | (physicalTime & 0xFF_FFFF_FFFF)
//
// - nodeID is in range 1...15 in every row the shipped generator stamped
//   (`HLCGenerator(nodeID: Int32.random(in: 1...0x0F))`). It fits in the low
//   8 bits and recovers exactly through the Int8 bit-pattern round trip that
//   `HLC(packed:)` uses.
// - logicalCount is a same-millisecond tie-break counter. It increments by 1 per
//   collision and resets to 0 when physical time advances. It never approaches
//   2^16 in real operation, so the low-16-bit mask loses nothing.
// - physicalTime keeps only its low 40 bits. Every real wall-clock value
//   (ms since the Unix epoch) that this system stamps falls in the band
//   [2^40, 2^41) ms, which runs from early November 2004 to early September
//   2039. Bit 40 is set and bits 41 and up are clear for every such value, so the
//   low 40 bits equal `physicalTime - 2^40`, and `(1 << 40) | low40` restores the
//   exact physicalTime.
//
// GUARD: `packed == 0` is the "never written" sentinel. A live HLCGenerator never
// stamps nodeID 0, so a real HLC cannot encode to 0. Zero means the column's SQL
// default was never overwritten. It decodes to `HLC.zero` and is never
// band-1-reconstructed, which would wrongly turn an absent value into a 2004-era
// timestamp.
import Foundation
import SubstrateTypes

public enum LegacyPackedHLCMigration {

    /// Reconstruct the full-width HLC a legacy `packed` value encoded,
    /// under the band-1 assumption described above. `packed == 0` returns
    /// `HLC.zero` unconditionally (the never-written sentinel), never
    /// band-1-reconstructed.
    public static func reconstruct(fromLegacyPacked packed: Int64) -> HLC {
        guard packed != 0 else { return .zero }
        let bits = UInt64(bitPattern: packed)
        let node = Int32(Int8(bitPattern: UInt8(truncatingIfNeeded: (bits >> 56) & 0xFF)))
        let logical = Int32(UInt16(truncatingIfNeeded: (bits >> 40) & 0xFFFF))
        let low40 = Int64(bits & 0xFF_FFFF_FFFF)
        let fullPhysicalTime = (Int64(1) << 40) | low40
        return HLC(physicalTime: fullPhysicalTime, logicalCount: logical, nodeID: node)
    }
}
