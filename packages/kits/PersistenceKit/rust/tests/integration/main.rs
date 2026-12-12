// Integration group: tests needing real files, real databases or real time.
// Modules are listed here because autotests is disabled.
#[path = "../common/mod.rs"]
mod common;
mod audit_table_exists_tests;
mod audit_table_exists_pg_tests;
mod bulk_write_durability_tests;
mod bulk_write_tests;
mod bulk_write_unwind_support;
mod bulk_write_unwind_tests;
mod cache_temp_store_tests;
mod checkpoint_wal_support;
mod checkpoint_wal_tests;
mod in_list_tests;
mod with_indices_dropped_support;
mod with_indices_dropped_refusals_tests;
mod with_indices_dropped_registration_tests;
mod with_indices_dropped_failures_tests;
mod with_indices_dropped_nesting_tests;
mod with_indices_dropped_unwind_tests;
mod index_collation_live_pg_tests;
mod journal_size_limit_tests;
mod sqlcipher_engine_version_file_tests;
mod sqlite_reopen_same_version_tests;
mod sqlite_snapshot_hlc_order_support;
mod sqlite_snapshot_hlc_order_tests;
mod sqlite_audit_qid_open_tests;
mod sqlite_long_name_audit_tests;
mod sqlite_audit_reason_migrate_tests;
mod sqlite_migrate_packed_index_drop_tests;
mod sqlite_migrate_hlc_columns_tests;
mod sqlite_new_open_busy_timeout_tests;
mod sqlite_integer_row_key_tests;
mod sqlite_header_lock_tests;
mod sqlite_open_classification_tests;
mod unobserved_update_tests;
mod transaction_ended_pre_read_tests;
