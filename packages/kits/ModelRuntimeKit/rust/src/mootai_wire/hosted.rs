use crate::process_policy;
use crate::{HostedPlacement, ModelPlacement};

/// A load's recorded placement as the host's: lower when it fell back, or
/// when the process started the model GPU-first. Swift twin:
/// `MootAIWire.hosted`.
pub fn hosted(placement: Option<ModelPlacement>) -> Option<HostedPlacement> {
    placement.map(|placement| HostedPlacement {
        unit: placement.unit,
        fallback_reason: placement.fallback_reason.or_else(|| process_policy::gpu_first_models()
            .contains(&placement.model).then(|| "started GPU-first (--gpu-first)".into())),
    })
}
