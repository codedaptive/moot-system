//! `StatsStore`'s not-open refusal: the public classifier, the refusal value and the
//! admission every public I/O method takes first.

use super::admission::Admission;
use super::StatsStore;

impl StatsStore {
    /// Return `true` exactly when `error` is the not-open refusal:
    /// `BackendUnavailable` whose reason equals `NOT_OPEN_REASON`.
    ///
    /// Any other case, or `BackendUnavailable` with another reason (a transient
    /// backend failure), returns `false`.
    pub fn is_not_open_refusal(error: &persistence_kit::StorageError) -> bool {
        matches!(
            error,
            persistence_kit::StorageError::BackendUnavailable { reason }
                if reason == Self::NOT_OPEN_REASON
        )
    }

    /// The not-open refusal value.
    pub(super) fn not_open_refusal() -> persistence_kit::StorageError {
        persistence_kit::StorageError::BackendUnavailable {
            reason: Self::NOT_OPEN_REASON.to_string(),
        }
    }

    /// Lifecycle guard: the first statement of every public I/O method, bound as
    /// `let _admission = self.require_open()?;` so the call stays admitted until it
    /// returns and `close()` waits for it.
    ///
    /// Returns the not-open refusal unless the instance is `opened`. The store-internal
    /// helpers `open()` calls (`seed_control_if_absent`, `run_monitoring_migration`) do
    /// not call it, because `open()` runs them under its own admission, before the
    /// state becomes `opened`.
    pub(super) fn require_open(&self) -> Result<Admission<'_>, persistence_kit::StorageError> {
        self.gate.admit_io().ok_or_else(Self::not_open_refusal)
    }
}
