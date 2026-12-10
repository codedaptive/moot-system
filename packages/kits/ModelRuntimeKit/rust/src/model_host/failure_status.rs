use super::{GPU_FIRST_HINT, ModelHostError, ModelLoadState, ModelLoadStatus};

/// Why `model`'s load failed, as `record_failure` records it: an engine refusal is
/// `Waiting`, with the `--gpu-first` value that runs it; anything else is `Off`.
pub(super) fn failure_status(model: &str, failure: &ModelHostError) -> ModelLoadStatus {
    match failure {
        ModelHostError::EngineRefused { model: refused, reason } => ModelLoadStatus { model: model.into(),
            state: ModelLoadState::Waiting, unit: None,
            reason: Some(format!("{reason}; {GPU_FIRST_HINT}{refused}\"")) },
        other => ModelLoadStatus { model: model.into(), state: ModelLoadState::Off, unit: None,
            reason: Some(match other {
                ModelHostError::Failed(reason) => reason.clone(),
                ModelHostError::NotHosted(_) => "not hosted by this process".into(),
                other => other.to_string(),
            }) },
    }
}
