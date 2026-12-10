//! list_snapshots: every snapshot, ordered by HLC ascending.

use super::{SnapshotId, SnapshotRecord, SNAPSHOT_REGISTRY_TABLE};
use crate::error::StorageResult;
use crate::predicate::OrderClause;
use crate::row_store::RowStore;
use crate::types::{Column, StorageRow, TypedValue};
use substrate_types::hlc::HLC;

/// List all snapshots, ordered by HLC ascending.
pub fn list_snapshots(row_store: &dyn RowStore) -> StorageResult<Vec<SnapshotRecord>> {
    let rows = row_store.query(
        SNAPSHOT_REGISTRY_TABLE,
        None,
        &[OrderClause::ascending(Column::new(
            SNAPSHOT_REGISTRY_TABLE,
            "hlc",
        ))],
        None,
        None,
    )?;
    Ok(rows.iter().filter_map(decode_snapshot_record).collect())
}

fn decode_snapshot_record(row: &StorageRow) -> Option<SnapshotRecord> {
    let id = match row.get("snapshot_id") {
        Some(TypedValue::Text(s)) => s.clone(),
        _ => return None,
    };
    let hlc = match row.get("hlc") {
        Some(TypedValue::Hlc(h)) => *h,
        // SQLite read-back returns Text for HLC columns; parse packed i64.
        Some(TypedValue::Text(s)) => {
            let packed: i64 = s.parse().ok()?;
            HLC::from_packed(packed as u64)
        }
        Some(TypedValue::Int(i)) => HLC::from_packed(*i as u64),
        _ => return None,
    };
    let created_at = match row.get("created_at") {
        Some(TypedValue::Timestamp(t)) => *t,
        Some(TypedValue::Int(i)) => *i,
        Some(TypedValue::Text(s)) => s.parse().ok()?,
        _ => return None,
    };
    let label = match row.get("label") {
        Some(TypedValue::Text(l)) => Some(l.clone()),
        _ => None,
    };
    Some(SnapshotRecord {
        snapshot_id: SnapshotId::new(id),
        hlc,
        label,
        created_at,
    })
}
