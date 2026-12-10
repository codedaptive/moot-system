use std::sync::Mutex;
use super::ModelPlacement;

/// The placements of this process's ladder loads: the latest per model, read
/// by the status readers, and the ones a worker child has not yet sent to its
/// parent (`take_unsent`, attached to its next response). Each record also
/// reaches the recording thread's load scope (`capturing`). Swift twin:
/// `ModelPlacements`.
#[derive(Default)]
pub struct ModelPlacements {
    pub(super) state: Mutex<(Vec<ModelPlacement>, Vec<ModelPlacement>)>,
}
