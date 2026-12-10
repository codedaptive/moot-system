//! The `_storagekit_meta` schema-version ledger: reads, the ledger probe and writes.

use super::*;

/// The integer version stored under `key` in `_storagekit_meta`: 0 when no
/// row exists (a fresh estate), `CorruptStoredValue` when the row's value is
/// not an integer, since reading it as 0 would replay the ladder from the
/// start.
pub(super) fn read_meta_version(client: &mut Client, key: &str) -> StorageResult<i32> {
    let rows = client
        .query(r#"SELECT "value" FROM "_storagekit_meta" WHERE "key" = $1"#, &[&key])
        .map_err(|e| StorageError::BackendError {
            underlying: format!("schema version {key}: {}", pg_err_text(&e)),
        })?;
    match rows.first() {
        None => Ok(0),
        Some(r) => {
            // A value that does not read as text is `CorruptStoredValue`, as
            // the rename's read of the same cell raises (SPEC I-3a).
            let s: String = read_cell(r, 0, "_storagekit_meta", "value")?;
            s.parse::<i32>().map_err(|_| StorageError::CorruptStoredValue {
                table: "_storagekit_meta".to_string(),
                column: "value".to_string(),
                stored_text: s.clone(),
            })
        }
    }
}

/// `read_meta_version` for a read-only caller: 0 when `_storagekit_meta` does
/// not exist, instead of the server's "relation does not exist" error. The
/// read-only registration of an estate that no kit has opened must read every
/// kit as version 0 and refuse by version, not fail on the missing ledger table.
/// The table is resolved through the connection's pinned search path, as every
/// other read of it is.
pub(super) fn read_meta_version_if_present(client: &mut Client, key: &str) -> StorageResult<i32> {
    let present = client
        .query("SELECT 1 FROM pg_class c WHERE c.oid = to_regclass('_storagekit_meta')", &[])
        .map_err(|e| StorageError::BackendError {
            underlying: format!("ledger probe: {}", pg_err_text(&e)),
        })?;
    if present.is_empty() {
        return Ok(0);
    }
    read_meta_version(client, key)
}

/// The schema ledger's state for `key`, read on one connection.
/// `Absent` exactly when `pg_class` holds no `relkind` `r` (table) or `p`
/// (partitioned table) row at `to_regclass(quote_ident('_storagekit_meta'))`,
/// resolved through the connection's pinned search path; the same relkind rule
/// as `table_exists`, so a view of that name is not a ledger. Otherwise
/// `Version` of `read_meta_version` (no row is 0, a non-integer value is
/// `CorruptStoredValue`). A failed probe or read is an error, never `Absent`.
/// Unlike `read_meta_version_if_present`, whose probe accepts any relation
/// kind, this answers whether the ledger base table exists.
pub(super) fn read_meta_ledger(client: &mut Client, key: &str) -> StorageResult<SchemaLedgerVersion> {
    if !base_table_exists(client, "_storagekit_meta")? {
        return Ok(SchemaLedgerVersion::Absent);
    }
    read_meta_version(client, key).map(SchemaLedgerVersion::Version)
}

/// Upsert `version` under `key` in `_storagekit_meta`.
fn write_meta_version(client: &mut Client, key: &str, version: i32) -> StorageResult<()> {
    client
        .execute(
            r#"INSERT INTO "_storagekit_meta" ("key", "value") VALUES ($1, $2)
               ON CONFLICT ("key") DO UPDATE SET "value" = excluded.value"#,
            &[&key, &version.to_string()],
        )
        .map_err(|e| StorageError::BackendError {
            underlying: format!("record schema version {key}: {}", pg_err_text(&e)),
        })?;
    Ok(())
}

/// Record `version` for `kit_id` (key `schema_version:<kit_id>`), and raise
/// the global `schema_version` key to it when it is higher: the global key is
/// the maximum across every kit on the estate (SPEC I-7).
pub(super) fn record_kit_version(client: &mut Client, kit_id: &str, version: i32) -> StorageResult<()> {
    write_meta_version(client, &format!("schema_version:{kit_id}"), version)?;
    if version > read_meta_version(client, "schema_version")? {
        write_meta_version(client, "schema_version", version)?;
    }
    Ok(())
}
