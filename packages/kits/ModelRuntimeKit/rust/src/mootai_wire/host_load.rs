use crate::{HostedPlacement, ModelPackageDescriptor, ModelPlacements, ModelRuntimeBackend, RuntimeFailure};
use super::hosted;

/// One load for the host: every listed file hashed again first
/// (`validate_assets`, so the child runs exactly the bytes the parent
/// admitted), then `load` with the judge digest, then the placement this load
/// recorded on its thread (the last one, when it recorded several; none, when
/// it recorded none), whatever other loads record meanwhile, a re-load of the
/// same model included.
pub(super) fn host_load(
    descriptor: &ModelPackageDescriptor, judge_template_sha256: Option<&str>,
    load: &dyn Fn(&ModelPackageDescriptor, Option<&str>) -> Result<Box<dyn ModelRuntimeBackend>, RuntimeFailure>,
) -> Result<(Box<dyn ModelRuntimeBackend>, Option<HostedPlacement>), RuntimeFailure> {
    descriptor.validate_assets()?;
    let (backend, placements) = ModelPlacements::capturing(|| load(descriptor, judge_template_sha256));
    Ok((backend?, hosted(placements.into_iter().last())))
}
