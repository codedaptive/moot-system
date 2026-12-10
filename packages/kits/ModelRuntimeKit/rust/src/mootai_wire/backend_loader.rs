use crate::protocol::runtime_failure_name;
use crate::{BackendLoader, ModelHostError, ModelPackageDescriptor, ModelRuntimeBackend, RuntimeFailure};
use super::host_load::host_load;

/// The host's backend loader over `load`, a kit's backend builder: the
/// descriptor's assets validated first, then `load` with the judge digest the
/// request sent, then this load's own placement (`host_load`). A failure is
/// off by its wire name (`Failed`). Swift twin: `MootAIWire.backendLoader`.
pub fn backend_loader(load: impl Fn(&ModelPackageDescriptor, Option<&str>) -> Result<Box<dyn ModelRuntimeBackend>, RuntimeFailure>
    + Send + Sync + 'static) -> BackendLoader {
    Box::new(move |descriptor, judge_template_sha256| host_load(descriptor, judge_template_sha256, &load)
        .map_err(|failure| ModelHostError::Failed(runtime_failure_name(&failure).into())))
}
