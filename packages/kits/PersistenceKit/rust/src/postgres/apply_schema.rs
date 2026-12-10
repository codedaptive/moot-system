//! `apply_schema`: schema application under the estate-open session advisory lock.

use super::*;

/// Session advisory-lock key that serialises the opening of an estate: schema
/// application and the migration ladder. The bytes spell ASCII "mootopen".
/// Must equal the Swift port's key (`PostgreSQLBackend.estateOpenLockKey`):
/// a Rust open and a Swift open of one database exclude each other only while
/// the keys match. Advisory locks are scoped to the current
/// database, so with one database per estate this key locks exactly one
/// estate. Pinned by `estate_open_lock_key_is_the_shared_mootopen_key`.
pub(super) const ESTATE_OPEN_LOCK_KEY: i64 = 0x6d6f_6f74_6f70_656e;

/// Open or migrate the estate to `schema` (SPEC I-7) under the estate-open
/// session advisory lock; the application itself, ladder included, is
/// `apply_schema_locked`.
///
/// Every open of a database shares one estate schema, so two storages opening
/// the same estate at once would run the same `CREATE ... IF NOT EXISTS`
/// statements against the same catalog; those are not atomic against each
/// other and the loser raises `unique_violation`. The ladder read-then-migrate
/// would race the same way. Holding the lock for the whole application makes
/// the second opener wait, then find the tables and the version already there.
/// A session lock (not a transaction lock) because the ladder runs its own
/// BEGIN/COMMIT per hop inside the application.
pub(super) fn apply_schema(
    conn: &mut PooledClient,
    schema_store: &Mutex<SharedSchema>,
    schema: &SchemaDeclaration,
) -> StorageResult<()> {
    conn.get_mut()
        .batch_execute(&format!("SELECT pg_advisory_lock({ESTATE_OPEN_LOCK_KEY})"))
        .map_err(|e| StorageError::BackendError {
            underlying: format!("ddl lock: {}", pg_err_text(&e)),
        })?;
    let result = apply_schema_locked(conn, schema_store, schema);
    // A connection the ladder discarded has already ended its session, which
    // released the lock. If the unlock itself fails the session state is
    // unknown: discard it, which also releases the lock.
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
