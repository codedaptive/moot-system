//! `Inner::require_activated`: the activation gate on every operation.

use super::*;

impl Inner {
    /// Refuse `step` on an admitted storage that is not activated, with
    /// `BackendError`. In every other phase, retry a pending synchronous
    /// restore (`retry_pending_synchronous_restore`) and refuse `step` with
    /// `BackendError` if it fails; with nothing pending `step` passes.
    pub(super) fn require_activated(&mut self, step: &str) -> StorageResult<()> {
        match self.phase {
            OpenPhase::Admitted(_) => Err(StorageError::BackendError {
                underlying: format!("{step}: admitted storage is not activated; call activate()"),
            }),
            OpenPhase::Ordinary | OpenPhase::Activated(_) => self.retry_pending_synchronous_restore(step),
        }
    }

}
