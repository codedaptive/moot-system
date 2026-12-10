use std::collections::BTreeMap;

use crate::protocol::{WorkerRequest, WorkerResponse, PROTOCOL_VERSION};
use crate::{ModelRuntimeBackend, RuntimeFailure};
use super::{run_on_backend, ClassifierLoader};

/// The answer to one request. Loading a package already loaded and unloading
/// one not loaded are acknowledged without work, so a parent's retry is safe.
/// Swift twin: `CoreAIClassifierWorkerLoop.answer`.
pub fn answer_classifier(request: &WorkerRequest, backends: &mut BTreeMap<String, Box<dyn ModelRuntimeBackend>>,
                         load: &mut ClassifierLoader<'_>) -> WorkerResponse {
    let id = request.request_id;
    if request.protocol_version != PROTOCOL_VERSION {
        return WorkerResponse::failure(id, format!("unsupported classifier worker protocol {}", request.protocol_version));
    }
    if request.operation_count() != 1 {
        return WorkerResponse::failure(id, "classifier worker request must select exactly one operation");
    }
    if request.is_model_operation() {
        return WorkerResponse::failure(id, "the classifier worker serves no encode, score or health operation");
    }
    if let Some(sent) = &request.classifier_load {
        let package_id = sent.descriptor.package_id.clone();
        if !backends.contains_key(&package_id) {
            match load(&sent.descriptor, sent.judge_template_sha256.as_deref()) {
                Ok(backend) => { backends.insert(package_id.clone(), backend); }
                Err(failure) => return WorkerResponse::runtime_failure(id, &failure),
            }
        }
        return WorkerResponse::acknowledgement(id, package_id);
    }
    if let Some(unload) = &request.classifier_unload {
        if let Some(mut backend) = backends.remove(&unload.package_id) { backend.unload(); }
        return WorkerResponse::acknowledgement(id, unload.package_id.clone());
    }
    let Some(package_id) = request.generate.as_ref().map(|g| &g.package_id).or(request.classify.as_ref().map(|c| &c.package_id)) else {
        return WorkerResponse::failure(id, "the classifier worker serves no extraction or shaped prompt");
    };
    match backends.get_mut(package_id) {
        Some(backend) => run_on_backend(request, backend.as_mut()),
        None => WorkerResponse::runtime_failure(id, &RuntimeFailure::UnsupportedPackage),
    }
}
