use crate::process_policy::{self, EngineRefusalRule};
use crate::protocol::runtime_failure_name;
use crate::{BackendLoader, ModelHostError, ModelPackageDescriptor, ModelRuntimeBackend, RuntimeFailure};
use super::host_load::host_load;
use super::LOAD_STOPPED_BY_REFUSAL_RULE;

/// `backend_loader` for a loader that gives the engine refusal rule's stop as
/// `ResourceDenied` (LLMLingua's ONNX ladder): under the Wait rule that
/// failure is `EngineRefused` for `label`, the host's waiting, restarted with
/// `--gpu-first <label>`; under any other rule, and for every other failure,
/// it is off by its wire name. Swift has no twin: its loaders throw
/// `ModelEngineRefusal`, which `MootAIWire.backendLoader` passes through.
pub fn backend_loader_with_refusal(label: &'static str,
    load: impl Fn(&ModelPackageDescriptor, Option<&str>) -> Result<Box<dyn ModelRuntimeBackend>, RuntimeFailure>
    + Send + Sync + 'static) -> BackendLoader {
    Box::new(move |descriptor, judge_template_sha256| host_load(descriptor, judge_template_sha256, &load)
        .map_err(|failure| match failure {
            RuntimeFailure::ResourceDenied if process_policy::engine_refusal_rule() == EngineRefusalRule::Wait =>
                ModelHostError::EngineRefused { model: label.into(), reason: LOAD_STOPPED_BY_REFUSAL_RULE.into() },
            failure => ModelHostError::Failed(runtime_failure_name(&failure).into()),
        }))
}
