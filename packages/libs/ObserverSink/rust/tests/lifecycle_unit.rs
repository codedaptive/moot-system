// lifecycle_unit.rs
//
// The lifecycle case that opens no store: Vector 5, the not-open refusal predicate
// (OBSERVERSINK_SPEC §9 item 18). The store cases are in tests/integration/lifecycle.rs.

use observer_sink::StatsStore;
use persistence_kit::StorageError;

/// The refusal reason, byte-identical in both ports (OBSERVERSINK_SPEC §4.5, "The not-open refusal").
const EXPECTED_NOT_OPEN_REASON: &str =
    "StatsStore is not open: call open() before any read or write; a closed store cannot be reopened";

// ─────────────────────────────────────────────────────────────────────────────
// Vector 5: the predicate identifies exactly the refusal
// ─────────────────────────────────────────────────────────────────────────────

#[test]
fn not_open_refusal_is_identified() {
    assert_eq!(StatsStore::NOT_OPEN_REASON, EXPECTED_NOT_OPEN_REASON);

    let refusal = StorageError::BackendUnavailable {
        reason: StatsStore::NOT_OPEN_REASON.to_string(),
    };
    assert!(StatsStore::is_not_open_refusal(&refusal));

    let other_reason = StorageError::BackendUnavailable {
        reason: "database is locked".to_string(),
    };
    assert!(!StatsStore::is_not_open_refusal(&other_reason));

    // Same text under another case is not the refusal: the case is part of the identity.
    let other_case = StorageError::InvalidQuery {
        detail: StatsStore::NOT_OPEN_REASON.to_string(),
    };
    assert!(!StatsStore::is_not_open_refusal(&other_case));
}
