// The shared fixture descriptor for host_registration_tests and runtime_failure_for_host_error_tests.
use model_runtime_kit::ModelPackageDescriptor;
use serde_json::json;

pub fn descriptor() -> ModelPackageDescriptor {
    serde_json::from_value(json!({"packageID":"package", "checkpointRevision":"r", "assets":[],
        "tokenizerHash":"", "architecture":"a", "precision":"fp16", "backendABI":"b", "adapterVersion":"v",
        "supportedTaskKinds":["classification"], "languages":["en"], "inputLimit":1, "outputLimit":0,
        "installedBytes":0, "estimatedPeakBytes":1})).unwrap()
}
