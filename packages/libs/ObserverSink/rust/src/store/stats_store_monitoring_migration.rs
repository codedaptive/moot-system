//! `StatsStore::run_monitoring_migration`: `open()`'s one-time settling of the
//! monitoring-source marker on an existing estate, in one transaction.

use std::collections::BTreeMap;

use persistence_kit::{
    Column, IsolationLevel, RowStore, Storage, StorageError, StoragePredicate, TypedValue,
};

use super::monitoring_migration_arm::MonitoringMigrationArm;
use super::{StatsStore, StatsStoreSchema};

impl StatsStore {
    /// Read the `monitoring` and `monitoring_source` rows, pick the arm with
    /// `MonitoringMigrationArm::select`, and make at most one write, the arm's, if any.
    ///
    /// The reads and the write run in one `BEGIN IMMEDIATE` transaction, through the
    /// transaction's row store only: the write lock is held from the first read to the
    /// write, so each write another handle makes lands before the first read or after
    /// the commit. A source of "user" or "unknown" selects no arm, so it is never
    /// changed here, and neither is the monitoring value written with it.
    pub(super) fn run_monitoring_migration(&self) -> Result<(), StorageError> {
        self.storage.transaction(IsolationLevel::Serializable, &mut |tx| {
            let rs = tx.row_store();
            let monitoring = read_control(rs.as_ref(), StatsStoreSchema::MONITORING_KEY)?;
            let source = read_control(rs.as_ref(), StatsStoreSchema::MONITORING_SOURCE_KEY)?;
            let (key, value) =
                match MonitoringMigrationArm::select(monitoring.as_deref(), source.as_deref()) {
                    // The source is already "default"; the lock keeps it so until commit.
                    Some(MonitoringMigrationArm::FlipOn) => (StatsStoreSchema::MONITORING_KEY, "1"),
                    Some(MonitoringMigrationArm::MarkUnknown) => {
                        (StatsStoreSchema::MONITORING_SOURCE_KEY, "unknown")
                    }
                    Some(MonitoringMigrationArm::MarkDefault) => {
                        (StatsStoreSchema::MONITORING_SOURCE_KEY, "default")
                    }
                    None => return Ok(()),
                };
            let mut row = BTreeMap::new();
            row.insert(StatsStoreSchema::KEY_COLUMN.to_string(), TypedValue::Text(key.to_string()));
            row.insert(
                StatsStoreSchema::CONTROL_VALUE_COLUMN.to_string(),
                TypedValue::Text(value.to_string()),
            );
            rs.upsert(StatsStoreSchema::CONTROL_TABLE, row, &[StatsStoreSchema::KEY_COLUMN.to_string()])?;
            Ok(())
        })
    }
}

/// The control value stored under `key`, `None` when the row is absent.
fn read_control(rs: &dyn RowStore, key: &str) -> Result<Option<String>, StorageError> {
    let predicate = StoragePredicate::Eq(
        Column {
            table: StatsStoreSchema::CONTROL_TABLE.to_string(),
            name: StatsStoreSchema::KEY_COLUMN.to_string(),
        },
        TypedValue::Text(key.to_string()),
    );
    let rows = rs.query(StatsStoreSchema::CONTROL_TABLE, Some(&predicate), &[], Some(1), None)?;
    Ok(rows.first().and_then(|row| match row.values.get(StatsStoreSchema::CONTROL_VALUE_COLUMN) {
        Some(TypedValue::Text(v)) => Some(v.clone()),
        _ => None,
    }))
}
