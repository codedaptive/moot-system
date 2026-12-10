//! Abort-trigger rollback, the pinned covering-index plan, and the repair connection's DQS setting.

use persistence_kit::Storage;

use super::estate_support::historical_estate;
use super::probe_support::covering;
use super::refusal_support::assert_abort_trigger_backend_error_and_rollback;
use super::support::{INDEXES, REPAIR_NOW_MS, TempDb, audit_schema, raw, storage_at};

#[test]
fn abort_after_index_rebuild_rolls_back_index_and_rows() {
    assert_abort_trigger_backend_error_and_rollback("abort", "pk-chrono forced abort");
}

#[test]
fn repair_abort_trigger_append_only_is_backend_error_and_rolls_back() {
    assert_abort_trigger_backend_error_and_rollback("abort_append_only", "pk-chrono append-only abort");
}

#[test]
fn repair_abort_trigger_unique_is_backend_error_and_rolls_back() {
    assert_abort_trigger_backend_error_and_rollback("abort_unique", "pk-chrono UNIQUE abort");
}

#[test]
fn covering_index_plan_is_pinned_for_both_projections() {
    // The detector compares entries only through covering scans. This pins that the production schema
    // provides them for both chronological indexes.
    let db = TempDb::new("plan");
    let storage = storage_at(&db.0);
    storage.open(&audit_schema()).expect("ordinary open of a fresh estate");
    let conn = raw(&db.0);
    for (index, columns) in INDEXES {
        assert!(covering(&conn, index, columns), "{index} must be a covering scan");
    }
}

#[cfg(feature = "test-support")]
#[test]
fn repair_connection_keeps_double_quoted_strings_off() {
    // The repair runs on the storage connection, which has double-quoted strings off after `new`. The
    // check holds before the repair and after a repair that wrote rows and indexes.
    let db = TempDb::new("dqs");
    historical_estate(&db.0);
    let storage = storage_at(&db.0);
    assert!(!storage.repair_connection_accepts_double_quoted_strings(), "off before the repair");
    storage.repair_audit_chronology(REPAIR_NOW_MS).expect("repair");
    assert!(!storage.repair_connection_accepts_double_quoted_strings(), "off after a repair that wrote");
}
