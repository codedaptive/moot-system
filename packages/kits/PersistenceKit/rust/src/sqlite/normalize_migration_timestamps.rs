//! Rewrite the migrations ledger's non-canonical timestamps.

use super::*;

/// Share exact signed epoch-millisecond conversion without changing ordinary open's
/// treatment of INTEGER zero. Explicit repair resolves both unknown sentinels at once.
pub(super) fn normalize_migration_timestamps(
    conn: &Connection,
    timestamp: &str,
    integer_zero_is_unknown: bool,
) -> StorageResult<()> {
    conn.execute(
        r#"UPDATE "_storagekit_migrations"
           SET "applied_at" = CASE
               WHEN ?1 AND typeof("applied_at") = 'integer' AND "applied_at" = 0
                   THEN ?2
               WHEN typeof("applied_at") = 'integer'
                   THEN strftime('%Y-%m-%dT%H:%M:%S',
                       CASE WHEN "applied_at" < 0 AND "applied_at" % 1000 != 0
                            THEN "applied_at" / 1000 - 1
                            ELSE "applied_at" / 1000
                       END,
                       'unixepoch'
                   ) || printf('.%03dZ',
                       CASE WHEN "applied_at" < 0 AND "applied_at" % 1000 != 0
                            THEN 1000 + "applied_at" % 1000
                            ELSE "applied_at" % 1000
                       END
                   )
               WHEN typeof("applied_at") = 'text'
                   AND "applied_at" = '1970-01-01T00:00:00.000Z'
                   THEN ?2
               ELSE "applied_at"
           END
           WHERE typeof("applied_at") = 'integer'
              OR (typeof("applied_at") = 'text'
                  AND "applied_at" = '1970-01-01T00:00:00.000Z')"#,
        rusqlite::params![integer_zero_is_unknown, timestamp],
    )
    .map_err(|e| StorageError::BackendError {
        underlying: format!("normalize migration timestamps: {e}"),
    })?;
    Ok(())
}
