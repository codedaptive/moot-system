//! The admission open on the SQLite backend (S-228; gates G3-G9 of the
//! pk-open-classify-race contract).
//!
//! - `SqliteStorage::admit` opens an EXISTING estate file without creating it,
//!   its parent or a key, classifies it under a shared lock, never changes the
//!   journal mode, never checkpoints on close, and refuses every write until
//!   `activate`. Nothing at the path is `Ok(None)`.
//!
//! "Unchanged" follows the S-228 Q1 ruling: the main file and any existing
//! `-wal` are byte-identical. The rollback-journal fixtures used here hold no
//! sidecar at all, so they must also gain none. The contract names a sha256
//! comparison; these tests compare the full file bytes, which is the stronger
//! check and needs no hashing crate.
//!
//! Every key and backup record lives in the test's scratch directory, through
//! `EstateConfiguration::with_install_key_backup`, so no test writes into
//! `$HOME`. The install-key cases (G7) are Rust-only: this port keys from
//! `db.key`, the Swift port from the configuration.
//!
//! Gate map (each test is the snake_case of its Swift twin in
//! `AdmissionOpenTests.swift` (and its +ZeroLengthMain, +PathBoundary,
//! +WritesBeforeActivate parts) or `BusyTimeoutBoundsTests.swift`, R-14):
//!   G3  g3_refused_admission_leaves_rollback_journal_file_byte_identical
//!   G4  g4_admission_close_keeps_a_crashed_writers_wal_frames
//!   G5  g5_admit_on_absent_file_returns_nil_and_creates_nothing,
//!       g5_admit_under_absent_parent_returns_nil_and_creates_nothing
//!   G6  g6_activate_runs_the_deferred_setup
//!   G7  g7_keyed_refused_admission_leaves_rollback_journal_file_byte_identical,
//!       g7_keyed_admit_on_absent_file_returns_nil_and_creates_nothing,
//!       g7_keyed_admit_under_absent_parent_returns_nil_and_creates_nothing
//!       Rust only (install key, `db.key`):
//!       g7_install_key_admission_with_db_key_present_writes_nothing_beside_the_file,
//!       g7_install_key_admission_with_db_key_absent_refuses_and_restores_nothing
//!   G8  g8_admitted_storage_refuses_schema_and_maintenance_before_activate,
//!       g8_admitted_storage_refuses_brackets_and_maintenance_writes_before_activate
//!   G9  g9_admit_on_zero_byte_file_reports_empty_and_leaves_it_empty
//!   Zero-length main beside a -wal:
//!       zero_length_main_beside_committed_wal_keyed_admit_is_not_empty,
//!       zero_length_main_beside_committed_wal_is_refused_by_admit,
//!       zero_length_main_beside_an_empty_wal_that_is_not_a_single_link_regular_file_is_refused,
//!       Rust only (install key): zero_length_main_beside_committed_wal_install_key_admit_is_refused
//!   Busy timeout (test-support): every_open_path_takes_the_bound_and_agrees
//!       (the conversion's twin, milliseconds_clamp_without_trapping, is the
//!       unit test in src/sqlite/admission/configure_held_connection.rs)
//!   Refusals: admission_refuses_a_non_sqlite_backend_as_invalid_configuration,
//!       admission_refuses_paths_that_name_no_estate_file (its `file:` URI
//!       cases are Rust only: this port opens with URIs enabled)
//!   B-35 empty_dataset_append_before_activate_is_refused,
//!        empty_audit_batch_before_activate_is_refused,
//!        dataset_create_and_drop_before_activate_are_refused_even_when_no_op,
//!        row_blob_audit_and_dataset_writes_before_activate_are_refused_and_leave_main_and_wal_unchanged,
//!        keyed_wal_estate_writes_before_activate_leave_main_and_wal_unchanged,
//!        transaction_before_activate_is_refused_and_its_callback_does_not_run,
//!        every_write_path_works_after_activate
//!   Open-step seam (test-support, `open_step_gates`):
//!       admit_refuses_a_wal_written_between_the_open_and_the_first_sql,
//!       admit_refuses_a_wal_written_before_the_second_passes_first_sql,
//!       second_wal_check_runs_before_the_key_decision

use crate::common::ScratchDir;

use persistence_kit::schema::{
    ColumnDeclaration, Migration, SchemaDeclaration, SchemaOperation, TableDeclaration,
};
use persistence_kit::{
    create_install_key, install_key_path, BackendConfiguration, Column, EstateConfiguration,
    EstateEncryptionConfig, InstallKeyBackup, SchemaLedgerVersion, SqliteEstateFileState,
    SqliteJournalFormat, SqliteStorage, Storage, StorageError, StoragePredicate, StorageResult,
    TypedValue,
};
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::time::SystemTime;

use persistence_kit::dataset_store::DatasetSchema;
use persistence_kit::{AuditEvent, IsolationLevel};
use substrate_types::hlc::HLC;

mod support;
mod fixture_support;
mod file_support;
mod zero_wal_support;
#[cfg(feature = "test-support")]
mod busy_support;
mod dataset_support;
mod admission_states;
mod keyed_admission;
mod refusals_before_activate;
mod zero_length_main;
#[cfg(feature = "test-support")]
mod busy_timeout;
mod non_estate_refusals;
mod phase_check;
#[cfg(feature = "test-support")]
mod open_step_cases;

use support::*;
use fixture_support::*;
use file_support::*;
use zero_wal_support::*;
#[cfg(feature = "test-support")]
use busy_support::*;
use dataset_support::*;
