use crate::{ModelPackageDescriptor, ModelRuntimeBackend, RuntimeFailure};
use super::{runtime_failure_for_host_error, BackendLoader, BackendRegistration};
use super::select_backend_loader::select_backend_loader;

/// `descriptor`'s package loaded under the one-match rule
/// (MODELRUNTIMEKIT_SPEC § The model worker program), its judge read against
/// `judge_template_sha256`. Returns the loaded backend, or a loader's error
/// as its `RuntimeFailure`:
/// - one registration matches: loaded through it; with none matching, through
///   `catch_all`;
/// - none matches and there is no `catch_all`: `None`, so the caller can try
///   its own loaders;
/// - two or more match: `UnsupportedPackage`, and nothing loads.
///
/// Swift has no twin: Swift applies its one-match rule only in
/// `backendLoader(for:)`, which `ModelHost.loadBackend` calls, and Swift's
/// `ModelHostError` has no `failed` case.
pub fn load_registered_backend(registrations: &[BackendRegistration], catch_all: Option<&BackendLoader>,
    descriptor: &ModelPackageDescriptor, judge_template_sha256: Option<&str>)
    -> Option<Result<Box<dyn ModelRuntimeBackend>, RuntimeFailure>> {
    select_backend_loader(registrations, catch_all, descriptor).map(|selected| selected.and_then(|load|
        load(descriptor, judge_template_sha256).map(|(backend, _)| backend)
            .map_err(|error| runtime_failure_for_host_error(&error))))
}
