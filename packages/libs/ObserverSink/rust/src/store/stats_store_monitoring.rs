//! `StatsStore`'s monitoring flag: `is_monitoring_enabled` and `set_monitoring_enabled`.

use persistence_kit::{Column, Storage, StoragePredicate, TypedValue};

use super::{StatsStore, StatsStoreSchema};

impl StatsStore {
    // MARK: - Monitoring flag

    /// Read the current monitoring enabled state from the control table.
    ///
    /// Returns `true` if the "monitoring" row has value "1", `false` otherwise.
    ///
    /// # Errors
    ///
    /// Returns the not-open refusal (`NOT_OPEN_REASON`) unless the store is
    /// opened (never `Ok(false)`), or the storage error of the read.
    pub fn is_monitoring_enabled(&self) -> Result<bool, persistence_kit::StorageError> {
        let _admission = self.require_open()?;
        let rs = self.storage.row_store();
        let predicate = StoragePredicate::Eq(
            Column {
                table: StatsStoreSchema::CONTROL_TABLE.to_string(),
                name: StatsStoreSchema::KEY_COLUMN.to_string(),
            },
            TypedValue::Text(StatsStoreSchema::MONITORING_KEY.to_string()),
        );
        let rows = rs.query(
            StatsStoreSchema::CONTROL_TABLE,
            Some(&predicate),
            &[],
            Some(1),
            None,
        )?;
        if let Some(row) = rows.first() {
            if let Some(TypedValue::Text(v)) =
                row.values.get(StatsStoreSchema::CONTROL_VALUE_COLUMN)
            {
                return Ok(v == "1");
            }
        }
        Ok(false)
    }

    /// Set the monitoring flag.
    ///
    /// Writes `monitoring_source` = "user", then the flag. `open()`'s migration
    /// reads and writes the control rows in one `BEGIN IMMEDIATE` transaction, so
    /// each of these writes lands before or after it, never inside it: an `open()`
    /// on another handle never changes a "user" (or "unknown") source, and never
    /// overwrites the flag written here.
    ///
    /// # Errors
    ///
    /// Returns the not-open refusal (`NOT_OPEN_REASON`) unless the store is
    /// opened, or the storage error of either upsert.
    pub fn set_monitoring_enabled(&self, enabled: bool) -> Result<(), persistence_kit::StorageError> {
        let _admission = self.require_open()?;
        // Source first: a migration that commits between the two writes reads "user" and makes no write.
        self.upsert_control_value(StatsStoreSchema::MONITORING_SOURCE_KEY, "user")?;
        self.upsert_control_value(
            StatsStoreSchema::MONITORING_KEY,
            if enabled { "1" } else { "0" },
        )?;
        Ok(())
    }
}
