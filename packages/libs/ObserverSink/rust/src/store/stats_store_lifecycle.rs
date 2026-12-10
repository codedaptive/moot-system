//! `StatsStore::open` (schema pass, control-row seeds, one-time monitoring-source
//! migration) and `StatsStore::close`.

use persistence_kit::Storage;

use super::make_schema::make_schema;
use super::{StatsStore, StatsStoreSchema};

impl StatsStore {
    // MARK: - Lifecycle

    /// Open the store and apply schema / migrations.
    ///
    /// Seeds the default control rows only if absent (seed-if-absent, NOT upsert).
    ///
    /// Rationale: upsert would overwrite an operator-set "monitoring" value on
    /// every process restart, resetting the persistent on/off switch on each
    /// relaunch. Seeding only when the row is missing means the first open installs
    /// the defaults and every subsequent open is a no-op for those rows.
    ///
    /// Monitoring defaults ON for new estates (seed "1"). The companion
    /// "monitoring_source" row is seeded as "default" only when "monitoring" itself
    /// was just seeded (a fresh estate). On an existing estate the one-time
    /// migration (`run_monitoring_migration`, one `BEGIN IMMEDIATE` transaction)
    /// settles the source marker:
    ///   (a) monitoring "0", source "default" → monitoring "1", source "default";
    ///   (b) monitoring "0", source absent    → monitoring kept "0", source "unknown";
    ///   (c) source absent, monitoring not "0" → source "default";
    /// and every other combination (including source "user" or "unknown") is left
    /// untouched, even when `set_monitoring_enabled` runs on another handle at the
    /// same time.
    ///
    /// Lifecycle: on success a `created` instance becomes `opened`. A second
    /// `open()` on an opened instance re-runs the same idempotent open. On failure
    /// the state is unchanged, so a `created` instance may retry. `open()` is an
    /// admitted call: a `close()` that starts during it waits for it, and the
    /// instance ends `closed`.
    ///
    /// # Errors
    ///
    /// On a closed instance, returns the not-open refusal (`NOT_OPEN_REASON`)
    /// without touching storage. Otherwise returns the storage error of the schema
    /// pass, a seed, or the migration.
    pub fn open(&self) -> Result<(), persistence_kit::StorageError> {
        // closed is terminal: refuse before any storage call.
        let _admission = self.gate.admit_open().ok_or_else(Self::not_open_refusal)?;
        let schema = make_schema();
        // apply_schema creates the declared tables and indices with IF NOT EXISTS, then
        // runs the declared migration steps still pending for this store. The v4 → v5
        // DropIndex therefore removes the single-column dropbox index on existing stores,
        // and the composite index exists on every store after the pass.
        self.storage.open(&schema)?;

        // Seed "monitoring" = "1" (on by default) only if absent.
        // Overwriting would reset the operator's on/off switch on every restart.
        // The return value says whether this open created the row, i.e. whether
        // this is a fresh estate.
        let is_new_monitoring_seed = self.seed_control_if_absent(
            StatsStoreSchema::MONITORING_KEY,
            "1",
        )?;

        if is_new_monitoring_seed {
            // Seed "monitoring_source" = "default" alongside the flag, only on a
            // fresh estate. The source marker distinguishes a seed/migration value
            // ("default") from an explicit operator choice ("user", written by
            // set_monitoring_enabled). On an existing estate the marker is settled
            // by the one-time migration below, never seeded blindly: seeding
            // "default" there would make an indeterminate "0" look migratable.
            self.seed_control_if_absent(
                StatsStoreSchema::MONITORING_SOURCE_KEY,
                "default",
            )?;
        }

        // Seed "retention_cutoff" = epoch-zero ISO-8601 only if absent.
        // Epoch zero indicates no retention pass has run yet.
        self.seed_control_if_absent(
            StatsStoreSchema::RETENTION_CUTOFF_KEY,
            "1970-01-01T00:00:00.000Z",
        )?;

        // One-time migration for existing estates only. After any arm runs
        // the source row is present, so a later open matches no arm and the
        // migration does not repeat.
        if !is_new_monitoring_seed {
            self.run_monitoring_migration()?;
        }

        // created -> opened. An opened store stays opened, and a close() that ran
        // concurrently with this open wins (the store stays closed); neither is an error.
        self.gate.mark_opened();
        Ok(())
    }

    /// Close the store cleanly. Idempotent.
    ///
    /// Marks the instance `closed` (from any state), so every later I/O call and
    /// `open()` return the not-open refusal, then waits for the calls already
    /// admitted (I/O calls and `open()`) to finish before closing storage. A call
    /// therefore either completes or is refused; none is cut off mid-way. Closing is
    /// terminal: the instance cannot be reopened. Concurrent closes all wait.
    ///
    /// The seed hook (`set_seed_hook`) runs inside `open()`'s admission, so a hook
    /// that called `close()` on the same instance would wait for itself.
    pub fn close(&self) -> Result<(), persistence_kit::StorageError> {
        self.gate.close();
        self.storage.close()
    }
}
