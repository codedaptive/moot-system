//! `PostgresStorage::archive_estate_id_schemas`: the entry point, its lock and its transaction.

use super::archive_sql_helpers::archive_err;
use super::move_estate_id_schemas::move_estate_id_schemas;
use super::ArchivedRelation;
use crate::postgres::{PooledClient, PostgresStorage, ESTATE_OPEN_LOCK_KEY};
use crate::{StorageError, StorageResult};

impl PostgresStorage {
    /// Moves every estate-ID schema in this database into `moot_archive` and
    /// returns one entry per relation moved, sorted by (source schema, source
    /// name) in byte order. Indexes and sequences are included. Needs no prior
    /// `open` or migrate: it runs on a pooled connection of its own. A second
    /// call finds the schemas empty and returns nothing.
    pub fn archive_estate_id_schemas(&self) -> StorageResult<Vec<ArchivedRelation>> {
        let mut conn = self.checkout()?;
        // Same session lock `open` takes, so an archive and an open of one
        // database exclude each other. A session lock, not a transaction lock,
        // because the move runs its own BEGIN and COMMIT inside it.
        conn.get_mut()
            .batch_execute(&format!("SELECT pg_advisory_lock({ESTATE_OPEN_LOCK_KEY})"))
            .map_err(|e| archive_err("lock", &e))?;
        let result = archive_in_transaction(&mut conn);
        // The lock is released whatever the move did. If the unlock fails the
        // session state is unknown: discard the connection, which ends the
        // session and so releases the lock.
        if let Some(client) = conn.client.as_mut() {
            if client
                .batch_execute(&format!("SELECT pg_advisory_unlock({ESTATE_OPEN_LOCK_KEY})"))
                .is_err()
            {
                conn.discard_in_place();
            }
        }
        result
    }
}

/// Runs the move in one transaction, committing only when every step has
/// succeeded, so a failed run leaves the database as it found it.
fn archive_in_transaction(conn: &mut PooledClient) -> StorageResult<Vec<ArchivedRelation>> {
    conn.get_mut().batch_execute("BEGIN").map_err(|e| archive_err("begin", &e))?;
    match move_estate_id_schemas(conn.get_mut()) {
        Ok(moved) => {
            if let Err(e) = conn.get_mut().batch_execute("COMMIT") {
                return Err(rollback_after(conn, archive_err("commit", &e)));
            }
            Ok(moved)
        }
        Err(e) => Err(rollback_after(conn, e)),
    }
}

/// Rolls back the open transaction after a failed step and returns the error
/// to report. A failed rollback leaves the connection in an unknown state, so
/// the connection is discarded rather than returned to the pool.
fn rollback_after(conn: &mut PooledClient, error: StorageError) -> StorageError {
    if conn.get_mut().batch_execute("ROLLBACK").is_err() {
        conn.discard_in_place();
    }
    error
}
