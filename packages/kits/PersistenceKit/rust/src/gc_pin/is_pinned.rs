//! is_pinned: whether a row's HLC is at or after the GC pin boundary.

use super::minimum_retainable_hlc;
use crate::row_store::RowStore;
use crate::error::StorageResult;
use substrate_types::hlc::HLC;

/// Check whether a row at the given HLC is pinned (must not be vacuumed).
/// A row is pinned if its HLC >= the minimum retainable HLC.
/// When no snapshots exist, nothing is pinned (returns false).
pub fn is_pinned(row_store: &dyn RowStore, row_hlc: HLC) -> StorageResult<bool> {
    match minimum_retainable_hlc(row_store)? {
        None => Ok(false),
        // Pinned if the row's HLC is at or after the oldest snapshot's HLC.
        Some(min_hlc) => Ok(row_hlc.packed() >= min_hlc.packed()),
    }
}
