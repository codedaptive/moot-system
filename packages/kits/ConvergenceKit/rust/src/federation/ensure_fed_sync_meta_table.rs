use super::*;

/// Create or upgrade the Federation side tables to
/// `fed_sync_schema_declaration`. Called from `enable()` before any
/// `apply_record`; `storage.migrate()` is forward-only and idempotent. Returns an
/// error string on failure (caller converts to SyncError).
pub(super) fn ensure_fed_sync_meta_table(storage: &dyn Storage) -> Result<(), String> {
    storage.migrate(&fed_sync_schema_declaration()).map_err(|e| e.to_string())
}
