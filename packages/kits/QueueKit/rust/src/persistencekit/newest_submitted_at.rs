// newest_submitted_at: the greatest submit HLC among one stream's "new" and "cur" rows.

use persistence_kit::{StoragePredicate, TypedValue};

use crate::error::QueueError;
use crate::job::{StreamId, HLC};

use super::{storage_err, PersistenceKitBackend, QUEUE_KIT_TABLE_NAME};

/// The greatest `submitted_at` among `stream`'s pending ("new") and in-flight
/// ("cur") rows, or `None`, read in one query (one snapshot) that moves
/// nothing. Every row is decoded and the greatest stamp is taken by the
/// (physical_time, logical_count, node_id) tuple of the decoded HLC, so the
/// answer does not depend on how a storage backend orders the columns.
/// A row that does not decode is skipped, as in every inspection read
/// (SPEC §6, Decode).
pub(super) fn newest_submitted_at(
    backend: &PersistenceKitBackend,
    stream: &StreamId,
) -> Result<Option<HLC>, QueueError> {
    let col = PersistenceKitBackend::col;
    let predicate = StoragePredicate::And(vec![
        StoragePredicate::In(
            col("status"),
            vec![TypedValue::Text("new".to_string()), TypedValue::Text("cur".to_string())],
        ),
        StoragePredicate::Eq(col("stream_id"), TypedValue::Text(stream.0.clone())),
    ]);
    let rows = backend.storage.row_store()
        .query(QUEUE_KIT_TABLE_NAME, Some(&predicate), &[], None, None)
        .map_err(storage_err)?;
    Ok(rows
        .iter()
        .filter_map(|r| PersistenceKitBackend::decode_row(r).ok())
        .map(|j| j.submitted_at)
        .max_by_key(|h| (h.physical_time, h.logical_count, h.node_id)))
}
